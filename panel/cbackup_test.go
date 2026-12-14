package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestComputerBackups(t *testing.T) {
	s, calls := testServer(t)
	s.cbDir, s.cbAvahi = t.TempDir(), filepath.Join(t.TempDir(), "tm.service")
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	post := func(path, body string) int { return do(h, "POST", path, body, hdr, c).Code }

	for name, body := range map[string]string{
		"bad name":  `{"name":"../x","user":"chris","kind":"mac"}`,
		"spaces":    `{"name":"my mac","user":"chris","kind":"mac"}`,
		"bad user":  `{"name":"mac1","user":"a b","kind":"mac"}`,
		"group":     `{"name":"mac1","user":"@staff","kind":"mac"}`,
		"bad kind":  `{"name":"mac1","user":"chris","kind":"phone"}`,
		"neg quota": `{"name":"mac1","user":"chris","kind":"mac","quotaGB":-1}`,
	} {
		if c := post("/api/cbackups/add", body); c != 400 {
			t.Errorf("%s: want 400, got %d", name, c)
		}
	}
	if code := post("/api/cbackups/add", `{"name":"mac1","user":"chris","kind":"mac","quotaGB":500}`); code != 200 {
		t.Fatalf("add mac: %d", code)
	}
	if code := post("/api/cbackups/add", `{"name":"mac1","user":"chris","kind":"other"}`); code != 409 {
		t.Errorf("duplicate: %d", code)
	}
	if code := post("/api/cbackups/add", `{"name":"pc1","user":"chris","kind":"other"}`); code != 200 {
		t.Fatalf("add pc: %d", code)
	}
	conf, _ := os.ReadFile(s.cfg.SharesFile)
	for _, want := range []string{"[Backup-mac1]", "fruit:time_machine = yes", "fruit:time_machine_max_size = 500G", "valid users = chris", "[Backup-pc1]"} {
		if !strings.Contains(string(conf), want) {
			t.Errorf("shares file lacks %q:\n%s", want, conf)
		}
	}
	// Only the Mac share gets Time Machine settings.
	pc := string(conf)[strings.Index(string(conf), "[Backup-pc1]"):]
	if strings.Contains(pc, "time_machine") {
		t.Error("Windows/Linux backup must not be a Time Machine share")
	}
	tm, _ := os.ReadFile(s.cbAvahi)
	if !strings.Contains(string(tm), "adVN=Backup-mac1") || strings.Contains(string(tm), "pc1") {
		t.Errorf("avahi file wrong:\n%s", tm)
	}
	_ = os.WriteFile(filepath.Join(s.cbDir, "mac1", "x.bin"), make([]byte, 1234), 0o600)
	w := do(h, "GET", "/api/cbackups", "", nil, c)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"usedBytes":1234`) || !strings.Contains(w.Body.String(), `"timeMachine":true`) {
		t.Errorf("list: %d %s", w.Code, w.Body)
	}
	if code := post("/api/cbackups/remove", `{"name":"../etc"}`); code != 400 {
		t.Errorf("bad remove: %d", code)
	}
	if code := post("/api/cbackups/remove", `{"name":"mac1"}`); code != 200 {
		t.Fatalf("remove: %d", code)
	}
	if _, err := os.Stat(filepath.Join(s.cbDir, "mac1", "x.bin")); err != nil {
		t.Error("removing the share must keep the backed-up files")
	}
	if _, err := os.Stat(s.cbAvahi); err == nil {
		t.Error("avahi file should go once no Time Machine share is left")
	}
	if !strings.Contains(strings.Join(*calls, "\n"), "testparm") {
		t.Error("Samba config should be validated")
	}
	if w := do(h, "GET", "/api/cbackups", "", nil, nil); w.Code != 401 {
		t.Errorf("signed out: %d", w.Code)
	}
}
