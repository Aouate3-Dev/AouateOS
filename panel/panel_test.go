package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"
)

// callsMu guards the recorded command list: jobs record from a goroutine.
var callsMu sync.Mutex

func snap(calls *[]string) string {
	callsMu.Lock()
	defer callsMu.Unlock()
	return strings.Join(*calls, "\n")
}

func testServer(t *testing.T) (*Server, *[]string) {
	t.Helper()
	s := newServer(Config{AdminGroups: []string{"sudo"}, SharesFile: t.TempDir() + "/shares.conf"})
	mu := &callsMu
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
	// Background jobs are recorded, not run: a test must never start a real tool.
	s.jobs.command = func(name string, args ...string) *exec.Cmd {
		mu.Lock()
		*calls = append(*calls, name+" "+strings.Join(args, " "))
		mu.Unlock()
		return exec.Command("true")
	}
	s.checkPW = func(u, p string) bool { return u == "chris" && p == "correct horse" }
	s.admin = func(u string) bool { return u == "chris" }
	s.elevation = false // most tests exercise the handlers; elevate_test.go covers the gate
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
		{"/api/network", `{"mode":"static","address":"192.168.1.20/24;reboot","gateway":"192.168.1.1","dns":"1.1.1.1"}`},
		{"/api/network", `{"mode":"static","address":"192.168.1.20/24","gateway":"10.9.9.9","dns":"1.1.1.1"}`},
		{"/api/network", `{"mode":"static","address":"192.168.1.20/24","gateway":"192.168.1.1","dns":"evil.example"}`},
		{"/api/network", `{"mode":"static","address":"192.168.1.255/24","gateway":"192.168.1.1","dns":"1.1.1.1"}`},
		{"/api/network", `{"mode":"bridge"}`},
		{"/api/network/backend", `{"backend":"ifupdown"}`},
		{"/api/snapshots", `{"action":"rollback","id":"1; reboot"}`},
		{"/api/snapshots", `{"action":"delete","id":"../../x"}`},
		{"/api/snapshots", `{"action":"wipe","id":"1"}`},
		{"/api/snapshots", `{"action":"create","note":"` + strings.Repeat("a", 200) + `"}`},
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
		if strings.Contains(c, "aouateos-snapshot rollback") || strings.Contains(c, "aouateos-snapshot delete") {
			t.Errorf("a rejected snapshot request still ran: %s", c)
		}
		if strings.Contains(c, "aouateos-net set") || strings.Contains(c, "aouateos-net use") {
			t.Errorf("a rejected network request still ran: %s", c)
		}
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

func TestNetworkSettings(t *testing.T) {
	good := []struct{ a, g, d string }{
		{"192.168.1.20/24", "192.168.1.1", "1.1.1.1 9.9.9.9"},
		{"10.0.0.5/8", "10.0.0.1", "10.0.0.1"},
		{"172.16.5.9/20", "172.16.15.254", "8.8.8.8,8.8.4.4"},
	}
	for _, g := range good {
		if _, err := checkStatic(g.a, g.g, g.d); err != nil {
			t.Errorf("%v should be fine: %v", g, err)
		}
	}
	bad := []struct{ a, g, d string }{
		{"192.168.1.20", "192.168.1.1", "1.1.1.1"},
		{"192.168.1.20/31", "192.168.1.1", "1.1.1.1"},
		{"192.168.1.20/7", "192.168.1.1", "1.1.1.1"},
		{"192.168.1.0/24", "192.168.1.1", "1.1.1.1"},
		{"192.168.1.255/24", "192.168.1.1", "1.1.1.1"},
		{"192.168.1.20/24", "192.168.1.20", "1.1.1.1"},
		{"192.168.1.20/24", "192.168.2.1", "1.1.1.1"},
		{"127.0.0.5/8", "127.0.0.1", "1.1.1.1"},
		{"169.254.1.5/16", "169.254.1.1", "1.1.1.1"},
		{"192.168.1.20/24", "192.168.1.1", ""},
		{"192.168.1.20/24", "192.168.1.1", "1.1.1.1 2.2.2.2 3.3.3.3 4.4.4.4"},
		{"192.168.1.20/24", "192.168.1.1", "dns.example"},
		{"fe80::1/64", "fe80::2", "1.1.1.1"},
	}
	for _, b := range bad {
		if _, err := checkStatic(b.a, b.g, b.d); err == nil {
			t.Errorf("%v should be refused", b)
		}
	}
}

func TestNetworkApply(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/network", "", nil, nil); w.Code != 401 {
		t.Errorf("network without login: %d", w.Code)
	}
	if w := do(h, "GET", "/api/network", "", nil, c); w.Code != 200 || !strings.Contains(w.Body.String(), `"ifaces":[]`) {
		t.Errorf("network status: %d %s", w.Code, w.Body)
	}
	body := `{"mode":"static","address":"192.168.1.20/24","gateway":"192.168.1.1","dns":"1.1.1.1, 9.9.9.9"}`
	if w := do(h, "POST", "/api/network", body, nil, c); w.Code != 403 {
		t.Errorf("network change without CSRF: %d", w.Code)
	}
	if w := do(h, "POST", "/api/network", body, hdr, c); w.Code != 200 {
		t.Fatalf("network change: %d %s", w.Code, w.Body)
	}
	want := netTool + " set --try 90 static 192.168.1.20/24 192.168.1.1 1.1.1.1 9.9.9.9"
	found := false
	for _, x := range *calls {
		if x == want {
			found = true
		}
	}
	if !found {
		t.Errorf("expected %q, got %q", want, *calls)
	}
	if w := do(h, "POST", "/api/network", `{"mode":"dhcp"}`, hdr, c); w.Code != 200 {
		t.Errorf("dhcp: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/network/confirm", `{}`, hdr, c); w.Code != 200 {
		t.Errorf("confirm: %d", w.Code)
	}
	if w := do(h, "POST", "/api/network/backend", `{"backend":"networkmanager"}`, hdr, c); w.Code != 200 {
		t.Errorf("backend: %d %s", w.Code, w.Body)
	}
}

func TestParseIfaces(t *testing.T) {
	js := `[{"ifname":"lo","operstate":"UNKNOWN","address":"00:00:00:00:00:00","addr_info":[{"local":"127.0.0.1","prefixlen":8,"scope":"host"}]},
	{"ifname":"br0","operstate":"UP","address":"52:54:00:aa:bb:cc","addr_info":[{"local":"192.168.1.20","prefixlen":24,"scope":"global"},{"local":"fe80::1","prefixlen":64,"scope":"link"}]},
	{"ifname":"enp1s0","operstate":"UP","address":"52:54:00:aa:bb:cc","master":"br0","addr_info":[]}]`
	got := parseIfaces(js)
	if len(got) != 2 || got[0].Name != "br0" || len(got[0].Addrs) != 1 || got[0].Addrs[0] != "192.168.1.20/24" || got[1].Master != "br0" || got[1].Addrs == nil {
		t.Errorf("parseIfaces: %+v", got)
	}
	if r := parseIfaces("not json"); r == nil || len(r) != 0 {
		t.Errorf("bad json should give an empty list, got %v", r)
	}
}

func TestParseSnapshots(t *testing.T) {
	got := parseSnapshots("0001|1700000000|fresh|Fresh install\n0003|1700005000|auto|Before package changes\ngarbage\n0002|1700001000|manual|my | note\n")
	if len(got) != 3 || got[0].ID != "0003" || got[2].ID != "0001" || got[1].Note != "my | note" || got[2].Kind != "fresh" {
		t.Errorf("parseSnapshots: %+v", got)
	}
	if r := parseSnapshots(""); r == nil || len(r) != 0 {
		t.Errorf("empty list should be [], got %v", r)
	}
}

func TestSnapshotAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/snapshots", "", nil, nil); w.Code != 401 {
		t.Errorf("snapshots without login: %d", w.Code)
	}
	if w := do(h, "GET", "/api/snapshots", "", nil, c); w.Code != 200 || !strings.Contains(w.Body.String(), `"enabled":false`) {
		t.Errorf("snapshots status: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/snapshots", `{"action":"create","note":"--kind auto  before the move"}`, hdr, c); w.Code != 200 {
		t.Fatalf("create: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/snapshots", `{"action":"rollback","id":"0004"}`, hdr, c); w.Code != 200 {
		t.Errorf("rollback: %d %s", w.Code, w.Body)
	}
	want := map[string]bool{snapTool + " create kind auto  before the move": false, snapTool + " rollback 0004": false}
	for _, x := range *calls {
		if _, ok := want[x]; ok {
			want[x] = true
		}
	}
	for k, v := range want {
		if !v {
			t.Errorf("expected call %q in %q", k, *calls)
		}
	}
}

func TestClientIPProxyTrust(t *testing.T) {
	mk := func(remote, xff string) *http.Request {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = remote
		if xff != "" {
			r.Header.Set("X-Forwarded-For", xff)
		}
		return r
	}
	defer func() { trustProxy = false }()
	trustProxy = false
	if got := clientIP(mk("127.0.0.1:5000", "10.0.0.9")); got != "127.0.0.1" {
		t.Errorf("without -trust-proxy the header must be ignored, got %s", got)
	}
	trustProxy = true
	if got := clientIP(mk("127.0.0.1:5000", "6.6.6.6, 10.0.0.9")); got != "10.0.0.9" {
		t.Errorf("last forwarded address expected, got %s", got)
	}
	if got := clientIP(mk("192.168.1.5:5000", "10.0.0.9")); got != "192.168.1.5" {
		t.Errorf("header from a non-local peer must be ignored, got %s", got)
	}
	if got := clientIP(mk("127.0.0.1:5000", "garbage")); got != "127.0.0.1" {
		t.Errorf("bad header falls back, got %s", got)
	}
}
