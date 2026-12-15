package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/user"
	"regexp"
	"strings"
	"sync"
	"time"
)

var userRe = regexp.MustCompile(`^[a-z_][a-z0-9_-]{0,31}$`)

// unixCheckPassword verifies a password with PAM's own helper, which reads
// /etc/shadow (any hash type, locked accounts fail). Needs root.
func unixCheckPassword(name, pw string) bool {
	if !userRe.MatchString(name) || pw == "" || len(pw) > 256 || strings.ContainsRune(pw, 0) {
		return false
	}
	cmd := exec.Command("/usr/sbin/unix_chkpwd", name, "nonull")
	cmd.Stdin = strings.NewReader(pw + "\x00")
	return cmd.Run() == nil
}

func (s *Server) isAdmin(name string) bool {
	u, err := user.Lookup(name)
	if err != nil {
		return false
	}
	ids, err := u.GroupIds()
	if err != nil {
		return false
	}
	for _, id := range ids {
		g, err := user.LookupGroupId(id)
		if err != nil {
			continue
		}
		for _, want := range s.cfg.AdminGroups {
			if g.Name == want {
				return true
			}
		}
	}
	return false
}

// ---- sessions ----

type session struct {
	User    string
	CSRF    string
	Created time.Time
	Last    time.Time
	// A signed-in session can look but not change anything until the user proves
	// who they are again (password, plus the 2FA code when it is on). Elevation
	// lapses after elevTTL without use and never lasts longer than elevMax.
	ElevatedAt    time.Time
	ElevatedUntil time.Time
}

const (
	elevTTL = 10 * time.Minute
	elevMax = time.Hour
)

func (ss *session) elevated(now time.Time) bool { return now.Before(ss.ElevatedUntil) }

type sessions struct {
	mu   sync.Mutex
	ttl  time.Duration
	byID map[string]*session
}

func newSessions(ttl time.Duration) *sessions {
	return &sessions{ttl: ttl, byID: map[string]*session{}}
}

func randToken(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

func (ss *sessions) create(user string) (string, *session) {
	ss.mu.Lock()
	defer ss.mu.Unlock()
	now := time.Now()
	for id, s := range ss.byID {
		if now.Sub(s.Last) > ss.ttl {
			delete(ss.byID, id)
		}
	}
	id := randToken(32)
	s := &session{User: user, CSRF: randToken(24), Created: now, Last: now}
	ss.byID[id] = s
	return id, s
}

func (ss *sessions) get(id string) *session {
	ss.mu.Lock()
	defer ss.mu.Unlock()
	s := ss.byID[id]
	if s == nil {
		return nil
	}
	now := time.Now()
	// Idle for 8 hours, or older than 24 hours: sign in again.
	if now.Sub(s.Last) > ss.ttl || now.Sub(s.Created) > 24*time.Hour {
		delete(ss.byID, id)
		return nil
	}
	s.Last = now
	return s
}

func (ss *sessions) drop(id string) {
	ss.mu.Lock()
	delete(ss.byID, id)
	ss.mu.Unlock()
}

// ---- brute-force limiter ----

type limiter struct {
	mu    sync.Mutex
	max   int
	block time.Duration
	byIP  map[string]*attempt
}
type attempt struct {
	fails int
	until time.Time
}

func newLimiter(max int, block time.Duration) *limiter {
	return &limiter{max: max, block: block, byIP: map[string]*attempt{}}
}

func (l *limiter) blocked(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	a := l.byIP[ip]
	return a != nil && time.Now().Before(a.until)
}

func (l *limiter) fail(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	a := l.byIP[ip]
	if a == nil {
		a = &attempt{}
		l.byIP[ip] = a
	}
	if time.Now().After(a.until) && !a.until.IsZero() {
		a.fails = 0
	}
	a.fails++
	if a.fails >= l.max {
		a.until = time.Now().Add(l.block)
		a.fails = 0
	}
}

func (l *limiter) ok(ip string) {
	l.mu.Lock()
	delete(l.byIP, ip)
	l.mu.Unlock()
}

// trustProxy is set with -trust-proxy when the panel sits behind the local
// web-names proxy (Caddy). Only then, and only for connections that come from
// this machine, is the forwarded client address believed.
var trustProxy bool

func clientIP(r *http.Request) string {
	h, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	if trustProxy {
		if ip := net.ParseIP(h); ip != nil && ip.IsLoopback() {
			// Caddy appends the address it saw, so the last entry is the one to trust.
			parts := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
			if f := net.ParseIP(strings.TrimSpace(parts[len(parts)-1])); f != nil {
				return f.String()
			}
		}
	}
	return h
}

// ---- handlers and middleware ----

const cookieName = "aouateos_session"

type ctxKey struct{}

func sameOrigin(r *http.Request) bool {
	o := r.Header.Get("Origin")
	if o == "" {
		return true // not sent by same-origin GET/fetch in some browsers; CSRF token still required
	}
	u, err := url.Parse(o)
	return err == nil && u.Host == r.Host
}

func (s *Server) current(r *http.Request) *session {
	c, err := r.Cookie(cookieName)
	if err != nil {
		return nil
	}
	return s.sess.get(c.Value)
}

// auth wraps an API handler: valid session, and for anything that changes
// state a matching CSRF token and a same-origin request.
func (s *Server) auth(h func(w http.ResponseWriter, r *http.Request, ss *session)) http.HandlerFunc {
	return s.authLimit(1<<20, h)
}

// authLimit is auth with a custom cap on request bodies (uploads need more than 1 MB).
func (s *Server) authLimit(maxBody int64, h func(w http.ResponseWriter, r *http.Request, ss *session)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ss := s.current(r)
		if ss == nil {
			fail(w, http.StatusUnauthorized, "not signed in")
			return
		}
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			if !sameOrigin(r) || subtle.ConstantTimeCompare([]byte(r.Header.Get("X-CSRF-Token")), []byte(ss.CSRF)) != 1 {
				fail(w, http.StatusForbidden, "bad request token; reload the page")
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, maxBody)
		}
		if s.needsElevation(r) && !s.useElevation(ss) {
			writeJSON(w, http.StatusForbidden, map[string]any{"error": "confirm your password to make changes", "elevate": true})
			return
		}
		h(w, r, ss)
	}
}

func (s *Server) audit(ss *session, r *http.Request, what string) {
	log.Printf("audit user=%s ip=%s %s", ss.User, clientIP(r), what)
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	ip := clientIP(r)
	if !sameOrigin(r) {
		fail(w, http.StatusForbidden, "bad origin")
		return
	}
	if s.limiter.blocked(ip) {
		fail(w, http.StatusTooManyRequests, "too many failed attempts; try again in a few minutes")
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4096)
	var in struct{ User, Password, Code string }
	if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
		fail(w, http.StatusBadRequest, "bad request")
		return
	}
	in.User = strings.ToLower(strings.TrimSpace(in.User))
	good := s.checkPW(in.User, in.Password) && s.admin(in.User)
	if !good {
		s.limiter.fail(ip)
		log.Printf("login failed user=%q ip=%s", in.User, ip)
		time.Sleep(700 * time.Millisecond)
		fail(w, http.StatusUnauthorized, "wrong username or password, or not an administrator")
		return
	}
	if s.totp.enabled(in.User) {
		if strings.TrimSpace(in.Code) == "" {
			writeJSON(w, 200, map[string]bool{"need2fa": true})
			return
		}
		if !s.totp.verify(in.User, in.Code, time.Now()) {
			s.limiter.fail(ip)
			log.Printf("login 2fa failed user=%q ip=%s", in.User, ip)
			time.Sleep(700 * time.Millisecond)
			fail(w, http.StatusUnauthorized, "that code isn't right")
			return
		}
	}
	s.limiter.ok(ip)
	id, ss := s.sess.create(in.User)
	http.SetCookie(w, &http.Cookie{
		Name: cookieName, Value: id, Path: "/", HttpOnly: true, Secure: true,
		SameSite: http.SameSiteStrictMode, MaxAge: 24 * 3600,
	})
	log.Printf("login ok user=%s ip=%s", ss.User, ip)
	writeJSON(w, 200, map[string]string{"user": ss.User, "csrf": ss.CSRF})
}

func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request, ss *session) {
	if c, err := r.Cookie(cookieName); err == nil {
		s.sess.drop(c.Value)
	}
	http.SetCookie(w, &http.Cookie{Name: cookieName, Value: "", Path: "/", MaxAge: -1, HttpOnly: true, Secure: true})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleSession(w http.ResponseWriter, r *http.Request) {
	ss := s.current(r)
	if ss == nil {
		writeJSON(w, 200, map[string]any{"user": nil})
		return
	}
	host, _ := os.Hostname()
	s.sess.mu.Lock()
	until := ss.ElevatedUntil.Unix()
	if !ss.elevated(time.Now()) {
		until = 0
	}
	s.sess.mu.Unlock()
	writeJSON(w, 200, map[string]any{"user": ss.User, "csrf": ss.CSRF, "host": host, "version": s.version, "elevation": s.elevation, "elevatedUntil": until})
}

// ---- TLS certificate ----

type certHolder struct {
	crt, key string
	cur      *tls.Certificate
	exp      time.Time
	mu       sync.Mutex
}

func (c *certHolder) get() (*tls.Certificate, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cur != nil && time.Until(c.exp) > 30*24*time.Hour {
		return c.cur, nil
	}
	return c.load(true)
}

func (c *certHolder) load(regen bool) (*tls.Certificate, error) {
	pair, err := tls.LoadX509KeyPair(c.crt, c.key)
	if err == nil {
		if leaf, perr := x509.ParseCertificate(pair.Certificate[0]); perr == nil {
			pair.Leaf = leaf
			if time.Until(leaf.NotAfter) > 30*24*time.Hour {
				c.cur, c.exp = &pair, leaf.NotAfter
				return c.cur, nil
			}
		}
	}
	if !regen {
		return nil, err
	}
	if err := writeSelfSigned(c.crt, c.key); err != nil {
		return nil, err
	}
	return c.load(false)
}

func loadOrCreateCert(crt, key string) (*certHolder, error) {
	c := &certHolder{crt: crt, key: key}
	if _, err := c.get(); err != nil {
		return nil, err
	}
	return c, nil
}

func writeSelfSigned(crtPath, keyPath string) error {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	host, _ := os.Hostname()
	names := []string{"localhost", host, host + ".local", host + ".lan"}
	ips := []net.IP{net.ParseIP("127.0.0.1"), net.ParseIP("::1")}
	if addrs, err := net.InterfaceAddrs(); err == nil {
		for _, a := range addrs {
			if ipn, ok := a.(*net.IPNet); ok && !ipn.IP.IsLinkLocalUnicast() {
				ips = append(ips, ipn.IP)
			}
		}
	}
	serial, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 100))
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: host, Organization: []string{"AouateOS"}},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(2 * 365 * 24 * time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              names,
		IPAddresses:           ips,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		return err
	}
	kb, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		return err
	}
	if err := os.WriteFile(keyPath, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: kb}), 0o600); err != nil {
		return err
	}
	return os.WriteFile(crtPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644)
}
