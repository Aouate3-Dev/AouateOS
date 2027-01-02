package main

import (
	"crypto/x509"
	"net"
	"os"
	"testing"
	"time"
)

func withNames(t *testing.T, host string, ips ...string) {
	oh, oa := certHost, certAddrs
	t.Cleanup(func() { certHost, certAddrs = oh, oa })
	certHost = func() string { return host }
	certAddrs = func() []net.IP {
		var out []net.IP
		for _, s := range ips {
			out = append(out, net.ParseIP(s))
		}
		return out
	}
}

func verifies(t *testing.T, c *certHolder, name string) error {
	t.Helper()
	cert, err := c.get()
	if err != nil {
		t.Fatal(err)
	}
	ca, err := readCert(c.caCrt)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(ca)
	_, err = cert.Leaf.Verify(x509.VerifyOptions{Roots: pool, DNSName: name, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}})
	return err
}

func TestPanelCA(t *testing.T) {
	withNames(t, "getacpotato", "10.0.0.22", "192.168.1.5", "203.0.113.9", "fe80::1")
	d := t.TempDir()
	c, err := loadOrCreateCert(d+"/c.pem", d+"/k.pem")
	if err != nil {
		t.Fatal(err)
	}
	for _, n := range []string{"getacpotato", "getacpotato.local", "localhost", "10.0.0.22", "192.168.1.5", "127.0.0.1"} {
		if err := verifies(t, c, n); err != nil {
			t.Errorf("a device that trusts the CA should accept %s: %v", n, err)
		}
	}
	if err := verifies(t, c, "203.0.113.9"); err == nil {
		t.Error("a public address must not be on the certificate")
	}
	// The CA can only vouch for this machine, never for real websites.
	ca, _ := readCert(c.caCrt)
	if !ca.IsCA || !ca.PermittedDNSDomainsCritical || len(ca.PermittedDNSDomains) == 0 || len(ca.PermittedIPRanges) == 0 {
		t.Errorf("CA should be fenced in: %+v", ca)
	}
	pool := x509.NewCertPool()
	pool.AddCert(ca)
	cert, _ := c.get()
	if _, err := cert.Leaf.Verify(x509.VerifyOptions{Roots: pool, DNSName: "example.com"}); err == nil {
		t.Error("certificate must not be valid for another website")
	}
	// The key stays private, the certificate is public.
	if fi, _ := os.Stat(d + "/ca-key.pem"); fi.Mode().Perm() != 0o600 {
		t.Errorf("CA key mode %v", fi.Mode().Perm())
	}
	if fi, _ := os.Stat(d + "/k.pem"); fi.Mode().Perm() != 0o600 {
		t.Errorf("key mode %v", fi.Mode().Perm())
	}
	// Restarting changes nothing.
	ca1, _ := os.ReadFile(d + "/ca.pem")
	crt1, _ := os.ReadFile(d + "/c.pem")
	c2, err := loadOrCreateCert(d+"/c.pem", d+"/k.pem")
	if err != nil {
		t.Fatal(err)
	}
	_ = c2
	ca2, _ := os.ReadFile(d + "/ca.pem")
	crt2, _ := os.ReadFile(d + "/c.pem")
	if string(ca1) != string(ca2) || string(crt1) != string(crt2) {
		t.Error("a restart must not re-issue anything")
	}

	// A new address: the certificate is re-issued, the CA (and so the devices' trust) stays.
	withNames(t, "getacpotato", "10.0.0.22", "10.0.0.99")
	c.checked = time.Time{}
	if err := verifies(t, c, "10.0.0.99"); err != nil {
		t.Errorf("new address should be covered: %v", err)
	}
	ca3, _ := os.ReadFile(d + "/ca.pem")
	if string(ca1) != string(ca3) {
		t.Error("the CA must stay the same when only an address changes")
	}

	// A new host name needs a new CA (the old one is fenced to the old name).
	withNames(t, "newname", "10.0.0.22")
	c.checked = time.Time{}
	if err := verifies(t, c, "newname"); err != nil {
		t.Errorf("renamed machine: %v", err)
	}
	ca4, _ := os.ReadFile(d + "/ca.pem")
	if string(ca1) == string(ca4) {
		t.Error("a renamed machine needs a new CA")
	}
}

func TestPanelCAMigratesSelfSigned(t *testing.T) {
	withNames(t, "box", "10.0.0.2")
	d := t.TempDir()
	// An old install: only a self-signed pair, no CA.
	c := &certHolder{crt: d + "/c.pem", key: d + "/k.pem", caCrt: d + "/ca.pem", caKey: d + "/ca-key.pem"}
	if err := c.issue(); err != nil {
		t.Fatal(err)
	}
	os.Remove(d + "/ca.pem")
	os.Remove(d + "/ca-key.pem")
	c2, err := loadOrCreateCert(d+"/c.pem", d+"/k.pem")
	if err != nil {
		t.Fatal(err)
	}
	if err := verifies(t, c2, "box"); err != nil {
		t.Errorf("old certificate should be replaced by one the CA signed: %v", err)
	}
}

func TestServeCA(t *testing.T) {
	s, _ := testServer(t)
	d := t.TempDir()
	if _, err := loadOrCreateCert(d+"/c.pem", d+"/k.pem"); err != nil {
		t.Fatal(err)
	}
	s.panelCA = d + "/ca.pem"
	w := do(s.routes(), "GET", "/ca.crt", "", nil, nil)
	if w.Code != 200 || w.Header().Get("Content-Type") != "application/x-x509-ca-cert" || !contains(w.Body.String(), "BEGIN CERTIFICATE") {
		t.Fatalf("ca.crt: %d %s", w.Code, w.Header())
	}
	if contains(w.Body.String(), "PRIVATE") {
		t.Fatal("the CA download must never hold a key")
	}
}
