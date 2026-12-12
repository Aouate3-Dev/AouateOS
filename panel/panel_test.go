package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func testServer(t *testing.T) (*Server, *[]string) {
	t.Helper()
	s := newServer(Config{AdminGroups: []string{"sudo"}, SharesFile: t.TempDir() + "/shares.conf"})
	var mu sync.Mutex
	calls := &[]string{}
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		mu.Lock()
		*calls = append(*calls, name+" "+strings.Join(args, " "))
		mu.Unlock()
		if name == "/usr/sbin/aouateos-firewall" {
			return "ssh              on   SSH from the LAN\npanel            on   Web panel\nplex             off  Plex\n", nil
		}
		return "", nil
	}
	s.checkPW = func(u, p string) bool { return u == "chris" && p == "correct horse" }
	s.admin = func(u string) bool { return u == "chris" }
	return s, calls
}

func do(h http.Handler, method, path, body string, hdr map[string]string, cookie *http.Cookie) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.Host = "panel.test"
	req.RemoteAddr = "192.168.1.10:5555"
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	if cookie != nil {
		req.AddCookie(cookie)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	return w
}

func login(t *testing.T, h http.Handler) (*http.Cookie, string) {
	t.Helper()
	w := do(h, "POST", "/api/login", `{"user":"chris","password":"correct horse"}`, nil, nil)
	if w.Code != 200 {
		t.Fatalf("login: %d %s", w.Code, w.Body)
	}
	var c *http.Cookie
	for _, x := range w.Result().Cookies() {
		if x.Name == cookieName {
			c = x
		}
	}
	if c == nil || !c.HttpOnly || !c.Secure || c.SameSite != http.SameSiteStrictMode {
		t.Fatalf("session cookie missing or weak: %+v", c)
	}
	i := strings.Index(w.Body.String(), `"csrf":"`)
	tok := w.Body.String()[i+8:]
	return c, tok[:strings.Index(tok, `"`)]
}

func TestAuthFlow(t *testing.T) {
	s, _ := testServer(t)
	h := s.routes()
	if w := do(h, "GET", "/api/firewall", "", nil, nil); w.Code != 401 {
		t.Fatalf("anonymous API call: want 401, got %d", w.Code)
	}
	if w := do(h, "POST", "/api/login", `{"user":"chris","password":"nope"}`, nil, nil); w.Code != 401 {
		t.Fatalf("bad password: want 401, got %d", w.Code)
	}
	if w := do(h, "POST", "/api/login", `{"user":"root","password":"correct horse"}`, nil, nil); w.Code != 401 {
		t.Fatalf("non-admin: want 401, got %d", w.Code)
	}
	c, tok := login(t, h)
	if w := do(h, "GET", "/api/firewall", "", nil, c); w.Code != 200 || !strings.Contains(w.Body.String(), `"panel"`) {
		t.Fatalf("firewall list: %d %s", w.Code, w.Body)
	}
	// State changes need the CSRF token and a same-origin request.
	body := `{"preset":"plex","on":true}`
	if w := do(h, "POST", "/api/firewall", body, nil, c); w.Code != 403 {
		t.Fatalf("no CSRF token: want 403, got %d", w.Code)
	}
	if w := do(h, "POST", "/api/firewall", body, map[string]string{"X-CSRF-Token": tok, "Origin": "https://evil.example"}, c); w.Code != 403 {
		t.Fatalf("foreign origin: want 403, got %d", w.Code)
	}
	if w := do(h, "POST", "/api/firewall", body, map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}, c); w.Code != 200 {
		t.Fatalf("valid request: %d %s", w.Code, w.Body)
	}
	do(h, "POST", "/api/logout", `{}`, map[string]string{"X-CSRF-Token": tok}, c)
	if w := do(h, "GET", "/api/firewall", "", nil, c); w.Code != 401 {
		t.Fatalf("after logout: want 401, got %d", w.Code)
	}
}

func TestLoginLockout(t *testing.T) {
	l := newLimiter(3, time.Minute)
	for i := 0; i < 3; i++ {
		if l.blocked("1.2.3.4") {
			t.Fatal("blocked too early")
		}
		l.fail("1.2.3.4")
	}
	if !l.blocked("1.2.3.4") {
		t.Fatal("should be blocked after 3 failures")
	}
	if l.blocked("5.6.7.8") {
		t.Fatal("other addresses must not be blocked")
	}
	l.ok("1.2.3.4")
	if l.blocked("1.2.3.4") {
		t.Fatal("success should clear the block")
	}
}

func TestInputValidation(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok}
	bad := []struct{ path, body string }{
		{"/api/services", `{"unit":"cron.service","action":"stop"}`},
		{"/api/services", `{"unit":"smbd.service","action":"mask"}`},
		{"/api/services", `{"unit":"aouateos-panel.service","action":"stop"}`},
		{"/api/vms", `{"name":"a; rm -rf /","action":"start"}`},
		{"/api/vms", `{"name":"web","action":"undefine"}`},
		{"/api/containers", `{"name":"--privileged","action":"start"}`},
		{"/api/firewall", `{"preset":"../etc/passwd","on":true}`},
		{"/api/firewall", `{"preset":"panel","on":false}`},
		{"/api/apps", `{"app":"evil","action":"install"}`},
		{"/api/power", `{"action":"explode"}`},
		{"/api/tools", `{"tool":"pentest; rm -rf /"}`},
		{"/api/tools", `{"tool":"../../bin/sh"}`},
		{"/api/shares", `{"name":"x","path":"/etc","readonly":false}`},
		{"/api/shares", `{"name":"global","path":"/srv","readonly":false}`},
		{"/api/samba/user", `{"user":"../root","password":"longenough1"}`},
		{"/api/samba/user", `{"user":"chris","password":"short"}`},
		{"/api/services", `{"unit":"smbd.service","action":"stop","extra":1}`},
	}
	for _, b := range bad {
		if w := do(h, "POST", b.path, b.body, hdr, c); w.Code < 400 || w.Code >= 500 {
			t.Errorf("%s %s: want 4xx, got %d %s", b.path, b.body, w.Code, w.Body)
		}
	}
	for _, c := range *calls {
		if strings.Contains(c, "rm -rf") || strings.Contains(c, "cron") || strings.Contains(c, "--privileged") || strings.Contains(c, "evil") {
			t.Errorf("a rejected request still ran a command: %s", c)
		}
	}
	if w := do(h, "GET", "/api/logs?unit=ssh.service;id", "", nil, c); w.Code != 400 {
		t.Errorf("log unit injection: want 400, got %d", w.Code)
	}
}

func TestShareFile(t *testing.T) {
	text := "# managed-by: aouateos\n\n[media]\n   comment = Media library\n   path = /srv/media\n   valid users = @media @admins\n   read only = no\n"
	sh := parseShares(text)
	if len(sh) != 1 || sh[0].Name != "media" || sh[0].Path != "/srv/media" || sh[0].Users != "@media @admins" || sh[0].ReadOnly {
		t.Fatalf("parse: %+v", sh)
	}
	add := renderShare(share{Name: "Photos", Path: "/srv", Users: "alice", ReadOnly: true})
	both := parseShares(text + add)
	if len(both) != 2 || !both[1].ReadOnly || both[1].Users != "alice" {
		t.Fatalf("render/parse: %+v", both)
	}
	out, found := removeShare(text+add, "media")
	if !found || strings.Contains(out, "[media]") || !strings.Contains(out, "[Photos]") || !strings.HasPrefix(out, "# managed-by") {
		t.Fatalf("remove: found=%v\n%s", found, out)
	}
	if err := validateShare(share{Name: "ok name", Path: "/srv"}); err != nil {
		t.Fatalf("valid share rejected: %v", err)
	}
	for _, p := range []string{"/srv/../etc", "relative", "/etc", "/srv/does-not-exist-xyz"} {
		if validateShare(share{Name: "x", Path: p}) == nil {
			t.Errorf("path %q should be rejected", p)
		}
	}
	if validateShare(share{Name: "x", Path: "/srv", Users: "a b;c"}) == nil {
		t.Error("user list with ; should be rejected")
	}
}

func TestSecurityHeadersAndStatic(t *testing.T) {
	s, _ := testServer(t)
	w := do(s.routes(), "GET", "/", "", nil, nil)
	if w.Code != 200 || !strings.Contains(w.Body.String(), "AouateOS") {
		t.Fatalf("index: %d", w.Code)
	}
	for _, h := range []string{"Content-Security-Policy", "X-Frame-Options", "Strict-Transport-Security", "X-Content-Type-Options"} {
		if w.Header().Get(h) == "" {
			t.Errorf("missing header %s", h)
		}
	}
	for _, f := range []string{"/app.js", "/style.css"} {
		if w := do(s.routes(), "GET", f, "", nil, nil); w.Code != 200 {
			t.Errorf("%s: %d", f, w.Code)
		}
	}
}

func TestCertificate(t *testing.T) {
	d := t.TempDir()
	c, err := loadOrCreateCert(d+"/c.pem", d+"/k.pem")
	if err != nil {
		t.Fatal(err)
	}
	cert, err := c.get()
	if err != nil || cert.Leaf == nil || time.Until(cert.Leaf.NotAfter) < 365*24*time.Hour {
		t.Fatalf("cert: %v %+v", err, cert)
	}
}
