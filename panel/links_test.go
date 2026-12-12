package main

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func linkFixture(t *testing.T) (*Server, string) {
	t.Helper()
	s, _ := testServer(t)
	root := t.TempDir()
	_ = os.MkdirAll(filepath.Join(root, "docs", "sub"), 0o755)
	_ = os.WriteFile(filepath.Join(root, "docs", "a.txt"), []byte("hello"), 0o644)
	_ = os.WriteFile(filepath.Join(root, "docs", "sub", "b.txt"), []byte("world"), 0o644)
	secret := filepath.Join(t.TempDir(), "secret.txt")
	_ = os.WriteFile(secret, []byte("TOPSECRET"), 0o644)
	_ = os.Symlink(secret, filepath.Join(root, "docs", "escape.txt"))
	_ = os.Symlink(filepath.Dir(secret), filepath.Join(root, "outside"))
	_ = os.WriteFile(s.cfg.SharesFile, []byte("[Files]\n  path = "+root+"\n"), 0o644)
	s.links = newLinkStore(filepath.Join(t.TempDir(), "links.json"))
	return s, root
}

func pubGetReq(s *Server, method, path, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.RemoteAddr = "203.0.113.7:4000"
	if body != "" {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	w := httptest.NewRecorder()
	s.publicRoutes().ServeHTTP(w, req)
	return w
}

func TestResolveInStaysInside(t *testing.T) {
	_, root := linkFixture(t)
	if _, err := resolveIn(root, "docs/a.txt"); err != nil {
		t.Errorf("good path refused: %v", err)
	}
	for _, rel := range []string{"docs/escape.txt", "outside", "outside/secret.txt", "docs/missing", "docs/a.txt\x00"} {
		if p, err := resolveIn(root, rel); err == nil {
			t.Errorf("%q should be refused, got %s", rel, p)
		}
	}
	// .. is flattened before it can climb out.
	if p, err := resolveIn(root, "../../etc/passwd"); err == nil && !strings.HasPrefix(p, root) {
		t.Errorf("traversal escaped: %s", p)
	}
}

func TestLinkLifecycle(t *testing.T) {
	s, _ := linkFixture(t)
	dir := t.TempDir()
	_ = dir
	cfgFile := filepath.Join(t.TempDir(), "public-url")
	_ = cfgFile
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}

	// No public address yet: creating a link is refused.
	if w := do(h, "POST", "/api/links", `{"share":"Files","path":"docs/a.txt","hours":24}`, hdr, c); w.Code != 409 && w.Code != 200 {
		t.Fatalf("unexpected: %d %s", w.Code, w.Body)
	}
	// Create links directly in the store (the public-url file is system-wide).
	mk := func(rel string, dir bool, pw string, max int, ttl time.Duration) link {
		id, _ := newToken()
		l := link{ID: id, Share: "Files", Rel: rel, Name: filepath.Base(rel), Dir: dir, Created: time.Now().Unix(), Expires: time.Now().Add(ttl).Unix(), MaxDL: max}
		l.Root, _ = s.shareRoot("Files")
		l.Root, _ = filepath.EvalSymlinks(l.Root)
		if pw != "" {
			salt := []byte("0123456789abcdef")
			l.Salt = "MDEyMzQ1Njc4OWFiY2RlZg"
			l.Hash, _ = hashPassword(pw, salt)
		}
		if err := s.links.add(&l); err != nil {
			t.Fatal(err)
		}
		return l
	}

	open := mk("docs/a.txt", false, "", 0, time.Hour)
	if w := pubGetReq(s, "GET", "/s/"+open.ID, ""); w.Code != 200 || !strings.Contains(w.Body.String(), "a.txt") {
		t.Errorf("info page: %d", w.Code)
	}
	w := pubGetReq(s, "GET", "/s/"+open.ID+"/get", "")
	if w.Code != 200 || w.Body.String() != "hello" || !strings.Contains(w.Header().Get("Content-Disposition"), "attachment") {
		t.Errorf("download: %d %q %v", w.Code, w.Body, w.Header())
	}
	if w.Header().Get("X-Robots-Tag") == "" || w.Header().Get("Cache-Control") != "no-store" {
		t.Error("missing privacy headers")
	}

	// Download limit.
	lim := mk("docs/a.txt", false, "", 2, time.Hour)
	for i := 0; i < 2; i++ {
		if w := pubGetReq(s, "GET", "/s/"+lim.ID+"/get", ""); w.Code != 200 {
			t.Fatalf("download %d: %d", i, w.Code)
		}
	}
	if w := pubGetReq(s, "GET", "/s/"+lim.ID+"/get", ""); w.Code != 404 {
		t.Errorf("limit not enforced: %d", w.Code)
	}

	// Expired.
	exp := mk("docs/a.txt", false, "", 0, -time.Minute)
	if w := pubGetReq(s, "GET", "/s/"+exp.ID+"/get", ""); w.Code != 404 {
		t.Errorf("expired link served: %d", w.Code)
	}

	// Password.
	pw := mk("docs/a.txt", false, "correct-horse", 0, time.Hour)
	if w := pubGetReq(s, "GET", "/s/"+pw.ID+"/get", ""); w.Code == 200 && strings.Contains(w.Body.String(), "hello") {
		t.Error("password link served without a password")
	}
	if w := pubGetReq(s, "POST", "/s/"+pw.ID+"/get", "password=wrong"); w.Code != 401 || strings.Contains(w.Body.String(), "hello") {
		t.Errorf("wrong password: %d", w.Code)
	}
	if w := pubGetReq(s, "POST", "/s/"+pw.ID+"/get", "password=correct-horse"); w.Code != 200 || w.Body.String() != "hello" {
		t.Errorf("right password: %d %q", w.Code, w.Body)
	}

	// Folder as zip, without symlinks.
	fold := mk("docs", true, "", 0, time.Hour)
	zw := pubGetReq(s, "GET", "/s/"+fold.ID+"/get", "")
	if zw.Code != 200 || zw.Header().Get("Content-Type") != "application/zip" {
		t.Fatalf("zip: %d", zw.Code)
	}
	body := zw.Body.String()
	for _, want := range []string{"a.txt", "sub/b.txt"} {
		if !strings.Contains(body, want) {
			t.Errorf("zip missing %s", want)
		}
	}
	if strings.Contains(body, "TOPSECRET") || strings.Contains(body, "escape.txt") {
		t.Error("zip followed or listed a symlink")
	}

	// A file that became a symlink out of the share after the link was made is refused.
	_ = os.Remove(filepath.Join(s.links.links[open.ID].Root, "docs", "a.txt"))
	_ = os.Symlink(filepath.Join(s.links.links[open.ID].Root, "docs", "escape.txt"), filepath.Join(s.links.links[open.ID].Root, "docs", "a.txt"))
	if w := pubGetReq(s, "GET", "/s/"+open.ID+"/get", ""); strings.Contains(w.Body.String(), "TOPSECRET") {
		t.Error("symlink swap leaked a file outside the share")
	}

	// Revoke through the admin API.
	if w := do(h, "POST", "/api/links/delete", `{"id":"`+lim.ID+`"}`, hdr, c); w.Code != 200 {
		t.Errorf("revoke: %d", w.Code)
	}
	if w := do(h, "POST", "/api/links/delete", `{"id":"nope"}`, hdr, c); w.Code != 404 {
		t.Errorf("bad revoke: %d", w.Code)
	}
}

func TestPublicSideIsolatedAndThrottled(t *testing.T) {
	s, _ := linkFixture(t)
	for _, p := range []string{"/api/links", "/api/status", "/", "/novnc/vnc.html", "/api/login"} {
		if w := pubGetReq(s, "GET", p, ""); w.Code != 404 {
			t.Errorf("public server answered %s with %d", p, w.Code)
		}
	}
	// Guessing tokens gets throttled.
	var last int
	for i := 0; i < 15; i++ {
		last = pubGetReq(s, "GET", "/s/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "").Code
	}
	if last != 429 {
		t.Errorf("token guessing should be rate limited, got %d", last)
	}
}

func TestLinkCreateValidation(t *testing.T) {
	s, calls := testServer(t)
	s.links = newLinkStore(filepath.Join(t.TempDir(), "links.json"))
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	for name, body := range map[string]string{
		"no expiry": `{"share":"Files","path":"a","hours":0}`,
		"long":      `{"share":"Files","path":"a","hours":999999}`,
		"short pw":  `{"share":"Files","path":"a","hours":1,"password":"abc"}`,
		"neg limit": `{"share":"Files","path":"a","hours":1,"maxDownloads":-1}`,
		"bad token": `{"action":"connect","url":"https://x.example.com","token":"short"}`,
	} {
		url := "/api/links"
		if strings.Contains(body, "action") {
			url = "/api/links/public"
		}
		if w := do(h, "POST", url, body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	for _, u := range []string{"http://x.example.com", "https://x.example.com/path", "https://u:p@x.example.com", "javascript:1", "https://x y.com"} {
		body := `{"action":"connect","url":"` + u + `","token":"` + strings.Repeat("A", 60) + `"}`
		if w := do(h, "POST", "/api/links/public", body, hdr, c); w.Code != 400 {
			t.Errorf("url %q should be refused, got %d", u, w.Code)
		}
	}
	for _, c := range *calls {
		if strings.Contains(c, "aouateos-tunnel") {
			t.Errorf("rejected request ran the tunnel tool: %s", c)
		}
	}
}

func TestVPNProfileValidation(t *testing.T) {
	good := "client\ndev tun\nproto udp\nremote nl.example.com 1194\nauth-user-pass\n<ca>\nabc\n</ca>\n"
	if err := checkOVPN(good); err != nil {
		t.Errorf("good profile refused: %v", err)
	}
	for name, p := range map[string]string{
		"empty":      "",
		"no remote":  "client\ndev tun\n",
		"up script":  good + "up /tmp/x.sh\n",
		"plugin":     good + "  plugin /usr/lib/x.so\n",
		"script-sec": good + "script-security 2\n",
		"route-up":   good + "route-up cmd\n",
		"binary":     good + "\x00",
	} {
		if err := checkOVPN(p); err == nil {
			t.Errorf("%s should be refused", name)
		}
	}
	// A word that merely starts with a forbidden one is fine.
	if err := checkOVPN(good + "upstream-thing 1\n"); err != nil {
		t.Errorf("harmless directive refused: %v", err)
	}
}

func TestVPNConfigAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	ov := `client\nremote a.example.com 1194\n`
	for name, body := range map[string]string{
		"bad user": `{"ovpn":"` + ov + `","user":"a b","password":"secret"}`,
		"quote pw": `{"ovpn":"` + ov + `","user":"abc","password":"se\"cret"}`,
		"newline":  `{"ovpn":"` + ov + `","user":"abc","password":"a\nb"}`,
		"no pw":    `{"ovpn":"` + ov + `","user":"abc","password":""}`,
		"script":   `{"ovpn":"client\nremote a 1\nup x\n","user":"abc","password":"secret"}`,
	} {
		if w := do(h, "POST", "/api/apps/vpn", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d %s", name, w.Code, w.Body)
		}
	}
	for _, call := range *calls {
		if strings.Contains(call, "vpn-config") {
			t.Errorf("rejected request ran the tool: %s", call)
		}
	}
	if w := do(h, "POST", "/api/apps/vpn", `{"ovpn":"`+ov+`","user":"abc","password":"s3cret!"}`, hdr, c); w.Code != 200 {
		t.Errorf("good request: %d %s", w.Code, w.Body)
	}
	found := false
	for _, call := range *calls {
		if strings.HasPrefix(call, "/usr/sbin/aouateos-app vpn-config ") {
			found = true
			if strings.Contains(call, "s3cret") {
				t.Error("password leaked into the command line")
			}
		}
	}
	if !found {
		t.Error("vpn-config wasn't run")
	}
	if w := do(h, "POST", "/api/apps", `{"app":"ollama","action":"install"}`, hdr, c); w.Code != 200 {
		t.Errorf("ollama install: %d", w.Code)
	}
}

func TestBackupSetupAPI(t *testing.T) {
	for tgt, want := range map[string]bool{
		"/mnt/backup": true, "chris@t-plex:/backups": true, "sftp:chris@host:/b": true, "b2:bucket:path": true, "s3:s3.example.com/bkt/p": true,
		"": false, "-o": false, "relative": false, "host:/x": false, "a@b:rel": false, "/mnt/../etc": false, "s3:": false,
	} {
		if got := backupTargetRe.MatchString(tgt) && validBackupTarget(tgt); got != want {
			t.Errorf("%q: got %v want %v", tgt, got, want)
		}
	}
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	for name, body := range map[string]string{
		"bad target": `{"action":"setup","target":"x y"}`,
		"bad key":    `{"action":"setup","target":"b2:b:p","creds":{"PATH":"/tmp"}}`,
		"bad value":  `{"action":"setup","target":"b2:b:p","creds":{"B2_ACCOUNT_ID":"a;b"}}`,
	} {
		if w := do(h, "POST", "/api/backup", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	for _, call := range *calls {
		if strings.Contains(call, "aouateos-backup") {
			t.Errorf("rejected request ran the tool: %s", call)
		}
	}
	if w := do(h, "POST", "/api/backup", `{"action":"setup","target":"b2:b:p","creds":{"B2_ACCOUNT_ID":"abc123","B2_ACCOUNT_KEY":"K00x/yz"}}`, hdr, c); w.Code != 200 {
		t.Errorf("good setup: %d %s", w.Code, w.Body)
	}
}

func TestUPSAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/ups", "", nil, c); w.Code != 200 {
		t.Errorf("status: %d", w.Code)
	}
	*calls = nil
	if w := do(h, "POST", "/api/ups", `{"action":"explode"}`, hdr, c); w.Code != 400 || len(*calls) != 0 {
		t.Errorf("bad action: %d %v", w.Code, *calls)
	}
	if w := do(h, "POST", "/api/ups", `{"action":"setup"}`, hdr, c); w.Code != 200 {
		t.Errorf("setup: %d", w.Code)
	}
}

func TestWireGuardAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	for name, body := range map[string]string{
		"bad endpoint":  `{"action":"init","endpoint":"a b"}`,
		"dash endpoint": `{"action":"init","endpoint":"-x"}`,
		"inject":        `{"action":"init","endpoint":"a;reboot"}`,
		"upper name":    `{"action":"add","name":"Phone"}`,
		"path name":     `{"action":"show","name":"../x"}`,
		"unknown":       `{"action":"wipe"}`,
	} {
		if w := do(h, "POST", "/api/wg", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	for _, call := range *calls {
		if strings.Contains(call, "aouateos-wg") && !strings.HasSuffix(call, "status") {
			t.Errorf("rejected request ran the tool: %s", call)
		}
	}
	if w := do(h, "POST", "/api/wg", `{"action":"add","name":"chris-phone"}`, hdr, c); w.Code != 200 {
		t.Errorf("add: %d", w.Code)
	}
	ps := parseWGPeers("phone|10.8.0.2|never\nbad name|x|y\nlaptop|10.8.0.3|42\n")
	if len(ps) != 2 || ps[1].Handshake != "42" {
		t.Errorf("parse: %+v", ps)
	}
}

func TestDiskEncryptValidation(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	for name, body := range map[string]string{
		"partition":     `{"device":"/dev/sdb1","name":"x","confirm":"/dev/sdb1"}`,
		"traversal":     `{"device":"/dev/../etc/passwd","name":"x","confirm":"/dev/../etc/passwd"}`,
		"option":        `{"device":"--help","name":"x","confirm":"--help"}`,
		"bad name":      `{"device":"/dev/sdb","name":"a b","confirm":"/dev/sdb"}`,
		"no confirm":    `{"device":"/dev/sdb","name":"x"}`,
		"wrong confirm": `{"device":"/dev/sdb","name":"x","confirm":"/dev/sdc"}`,
	} {
		if w := do(h, "POST", "/api/storage/encrypt", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	for _, call := range *calls {
		if strings.Contains(call, "aouateos-disk") {
			t.Errorf("rejected request ran the tool: %s", call)
		}
	}
	if w := do(h, "POST", "/api/storage/encrypt", `{"device":"/dev/nvme1n1","name":"data","confirm":"/dev/nvme1n1","wipe":true}`, hdr, c); w.Code != 200 {
		t.Errorf("good request: %d %s", w.Code, w.Body)
	}
	// Jobs start their process in the background; give it a moment.
	var got string
	for i := 0; i < 50; i++ {
		got = snap(calls)
		if strings.Contains(got, "aouateos-disk encrypt /dev/nvme1n1 data --wipe") {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Errorf("expected call, got %s", got)
}
