package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// The panel's HTTPS certificate. Browsers always warn about a plain self-signed certificate. So the
// panel makes its own small certificate authority (CA) once, and signs the panel's certificate with it.
// Install the CA's public certificate (/ca.crt) on a device once and the warning is gone there.
//
// The CA is fenced in: it can only vouch for this machine's own names and for private addresses, so even
// if its key were stolen it could not be used against you on real websites. The key never leaves
// this machine (root-only file in the panel's state folder).

var (
	certHost  = func() string { h, _ := os.Hostname(); return h }
	certAddrs = func() []net.IP {
		var ips []net.IP
		if addrs, err := net.InterfaceAddrs(); err == nil {
			for _, a := range addrs {
				if ipn, ok := a.(*net.IPNet); ok {
					ips = append(ips, ipn.IP)
				}
			}
		}
		return ips
	}
	// What the CA may vouch for: private and Tailscale addresses only.
	caIPRanges = mustCIDRs("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "127.0.0.0/8", "::1/128", "fc00::/7")
)

func mustCIDRs(s ...string) []*net.IPNet {
	var out []*net.IPNet
	for _, c := range s {
		_, n, err := net.ParseCIDR(c)
		if err != nil {
			panic(err)
		}
		out = append(out, n)
	}
	return out
}

func permittedIP(ip net.IP) bool {
	if ip == nil || ip.IsLinkLocalUnicast() || ip.IsUnspecified() {
		return false
	}
	for _, n := range caIPRanges {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

// certNames: the names and addresses the panel's certificate covers.
func certNames() (dns []string, ips []net.IP) {
	host := certHost()
	dns = []string{"localhost"}
	if host != "" && host != "localhost" {
		dns = append(dns, host, host+".local", host+".lan")
	}
	ips = []net.IP{net.ParseIP("127.0.0.1"), net.ParseIP("::1")}
	seen := map[string]bool{"127.0.0.1": true, "::1": true}
	for _, ip := range certAddrs() {
		if permittedIP(ip) && !seen[ip.String()] {
			seen[ip.String()] = true
			ips = append(ips, ip)
		}
	}
	return
}

type certHolder struct {
	crt, key     string
	caCrt, caKey string
	cur          *tls.Certificate
	exp          time.Time
	checked      time.Time
	mu           sync.Mutex
}

func (c *certHolder) get() (*tls.Certificate, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	// Re-check now and then: a new IP address or a new host name needs a new certificate.
	if c.cur != nil && time.Until(c.exp) > 30*24*time.Hour && time.Since(c.checked) < 2*time.Minute {
		return c.cur, nil
	}
	return c.load(true)
}

func readCert(path string) (*x509.Certificate, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	blk, _ := pem.Decode(b)
	if blk == nil {
		return nil, errors.New("no certificate in " + path)
	}
	return x509.ParseCertificate(blk.Bytes)
}

func (c *certHolder) leafOK(leaf *x509.Certificate) bool {
	if time.Until(leaf.NotAfter) <= 30*24*time.Hour {
		return false
	}
	ca, err := readCert(c.caCrt)
	if err != nil || leaf.CheckSignatureFrom(ca) != nil || !caOK(ca) {
		return false
	}
	dns, ips := certNames()
	have := map[string]bool{}
	for _, n := range leaf.DNSNames {
		have[n] = true
	}
	for _, n := range dns {
		if !have[n] {
			return false
		}
	}
	for _, ip := range ips {
		found := false
		for _, l := range leaf.IPAddresses {
			if l.Equal(ip) {
				found = true
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// caOK: the CA is still good for a year and is fenced to this machine's current host name.
func caOK(ca *x509.Certificate) bool {
	if !ca.IsCA || time.Until(ca.NotAfter) < 365*24*time.Hour {
		return false
	}
	host := certHost()
	for _, d := range ca.PermittedDNSDomains {
		if d == host {
			return true
		}
	}
	return false
}

func (c *certHolder) load(regen bool) (*tls.Certificate, error) {
	pair, err := tls.LoadX509KeyPair(c.crt, c.key)
	if err == nil {
		if leaf, perr := x509.ParseCertificate(pair.Certificate[0]); perr == nil {
			pair.Leaf = leaf
			if c.leafOK(leaf) {
				c.cur, c.exp, c.checked = &pair, leaf.NotAfter, time.Now()
				return c.cur, nil
			}
		}
	}
	if !regen {
		if err == nil {
			err = errors.New("the new certificate didn't pass its own check")
		}
		return nil, err
	}
	if err := c.issue(); err != nil {
		return nil, err
	}
	return c.load(false)
}

func loadOrCreateCert(crt, key string) (*certHolder, error) {
	dir := filepath.Dir(crt)
	c := &certHolder{crt: crt, key: key, caCrt: filepath.Join(dir, "ca.pem"), caKey: filepath.Join(dir, "ca-key.pem")}
	if _, err := c.get(); err != nil {
		return nil, err
	}
	return c, nil
}

func newSerial() *big.Int {
	n, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 100))
	return n
}

func writeKey(path string, k *ecdsa.PrivateKey) error {
	kb, err := x509.MarshalECPrivateKey(k)
	if err != nil {
		return err
	}
	return os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: kb}), 0o600)
}

func writeCertFile(path string, der []byte) error {
	return os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644)
}

// ensureCA loads the CA, or makes a new one when there is none, it is nearly expired, or the host name changed
// (devices then need the new CA certificate).
func (c *certHolder) ensureCA() (*x509.Certificate, *ecdsa.PrivateKey, error) {
	if ca, err := readCert(c.caCrt); err == nil && caOK(ca) {
		if b, err := os.ReadFile(c.caKey); err == nil {
			if blk, _ := pem.Decode(b); blk != nil {
				if k, err := x509.ParseECPrivateKey(blk.Bytes); err == nil {
					return ca, k, nil
				}
			}
		}
	}
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, err
	}
	host := certHost()
	if host == "" {
		host = "localhost"
	}
	tmpl := &x509.Certificate{
		SerialNumber:                newSerial(),
		Subject:                     pkix.Name{CommonName: "AouateOS local CA (" + host + ")", Organization: []string{"AouateOS"}},
		NotBefore:                   time.Now().Add(-time.Hour),
		NotAfter:                    time.Now().Add(10 * 365 * 24 * time.Hour),
		KeyUsage:                    x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
		BasicConstraintsValid:       true,
		IsCA:                        true,
		MaxPathLen:                  0,
		MaxPathLenZero:              true,
		PermittedDNSDomainsCritical: true,
		PermittedDNSDomains:         []string{host, host + ".local", host + ".lan", "localhost"},
		PermittedIPRanges:           caIPRanges,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &k.PublicKey, k)
	if err != nil {
		return nil, nil, err
	}
	if err := writeKey(c.caKey, k); err != nil {
		return nil, nil, err
	}
	if err := writeCertFile(c.caCrt, der); err != nil {
		return nil, nil, err
	}
	ca, err := x509.ParseCertificate(der)
	return ca, k, err
}

// issue makes a new panel certificate signed by the CA.
func (c *certHolder) issue() error {
	ca, caKey, err := c.ensureCA()
	if err != nil {
		return err
	}
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	host := certHost()
	dns, ips := certNames()
	tmpl := &x509.Certificate{
		SerialNumber:          newSerial(),
		Subject:               pkix.Name{CommonName: host, Organization: []string{"AouateOS"}},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(800 * 24 * time.Hour), // Apple devices refuse more than 825 days
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              dns,
		IPAddresses:           ips,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, ca, &k.PublicKey, caKey)
	if err != nil {
		return err
	}
	if err := writeKey(c.key, k); err != nil {
		return err
	}
	return writeCertFile(c.crt, der)
}

// handleCA hands out the CA's public certificate. It is public by nature (it holds no secret), and it is
// available without signing in so a new phone can fetch it before trusting the panel.
func (s *Server) handleCA(w http.ResponseWriter, r *http.Request) {
	if s.panelCA == "" {
		http.NotFound(w, r)
		return
	}
	b, err := os.ReadFile(s.panelCA)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "application/x-x509-ca-cert")
	w.Header().Set("Content-Disposition", `attachment; filename="aouateos-panel-ca.crt"`)
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(b)
}
