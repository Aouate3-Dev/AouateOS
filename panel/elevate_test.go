package main

import (
	"strings"
	"testing"
	"time"
)

func TestElevationGate(t *testing.T) {
	s, calls := testServer(t)
	s.elevation = true
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}

	// Looking is allowed, changing is not.
	if w := do(h, "GET", "/api/overview", "", nil, c); w.Code != 200 {
		t.Fatalf("read-only GET should work unelevated: %d", w.Code)
	}
	w := do(h, "POST", "/api/vms", `{"name":"web","action":"start"}`, hdr, c)
	if w.Code != 403 || !strings.Contains(w.Body.String(), `"elevate":true`) {
		t.Fatalf("change without elevation: %d %s", w.Code, w.Body)
	}
	if strings.Contains(snap(calls), "virsh") {
		t.Errorf("a command ran without elevation:\n%s", snap(calls))
	}
	for _, p := range []string{"/api/fm?path=/", "/api/fm/download?path=/etc/shadow", "/api/terminal/ws", "/api/vms/console/web", "/api/files"} {
		if w := do(h, "GET", p, "", nil, c); w.Code != 403 {
			t.Errorf("GET %s should need elevation, got %d", p, w.Code)
		}
	}

	// Wrong password does not elevate; right one does.
	if w := do(h, "POST", "/api/elevate", `{"password":"nope"}`, hdr, c); w.Code != 401 {
		t.Errorf("wrong password: %d", w.Code)
	}
	if w := do(h, "POST", "/api/elevate", `{"password":"correct horse"}`, hdr, c); w.Code != 200 || !strings.Contains(w.Body.String(), `"elevated":true`) {
		t.Fatalf("elevate: %d %s", w.Code, w.Body)
	}
	if w := do(h, "GET", "/api/session", "", nil, c); !strings.Contains(w.Body.String(), `"elevatedUntil":`) || strings.Contains(w.Body.String(), `"elevatedUntil":0`) {
		t.Errorf("session should report elevation: %s", w.Body)
	}
	if w := do(h, "POST", "/api/vms", `{"name":"web","action":"start"}`, hdr, c); w.Code == 403 {
		t.Errorf("elevated change refused: %s", w.Body)
	}

	// Dropping elevation puts the gate back.
	do(h, "POST", "/api/elevate/drop", `{}`, hdr, c)
	if w := do(h, "POST", "/api/vms", `{"name":"web","action":"start"}`, hdr, c); w.Code != 403 {
		t.Errorf("after drop: %d", w.Code)
	}
}

func TestElevationExpiryAndSlide(t *testing.T) {
	s, _ := testServer(t)
	s.elevation = true
	_, ss := s.sess.create("chris")
	if s.useElevation(ss) {
		t.Fatal("fresh session must not be elevated")
	}
	now := time.Now()
	ss.ElevatedAt, ss.ElevatedUntil = now.Add(-5*time.Minute), now.Add(time.Minute)
	if !s.useElevation(ss) {
		t.Fatal("active elevation refused")
	}
	if ss.ElevatedUntil.Sub(now) < 9*time.Minute {
		t.Errorf("use should extend elevation, until=%v", ss.ElevatedUntil.Sub(now))
	}
	// It never outlives elevMax.
	ss.ElevatedAt, ss.ElevatedUntil = now.Add(-59*time.Minute), now.Add(time.Minute)
	s.useElevation(ss)
	if ss.ElevatedUntil.After(ss.ElevatedAt.Add(elevMax)) {
		t.Error("elevation extended past the one-hour cap")
	}
	ss.ElevatedAt, ss.ElevatedUntil = now.Add(-2*time.Hour), now.Add(-time.Minute)
	if s.useElevation(ss) {
		t.Error("expired elevation accepted")
	}
}

func TestElevationNeeds2FA(t *testing.T) {
	s, _ := testServer(t)
	s.elevation = true
	s.totp = newTOTPStore(t.TempDir() + "/totp.json")
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	s.totp.users["chris"] = &totpUser{Secret: "JBSWY3DPEHPK3PXP", Enabled: true}
	if w := do(h, "POST", "/api/elevate", `{"password":"correct horse"}`, hdr, c); !strings.Contains(w.Body.String(), `"need2fa":true`) {
		t.Errorf("2FA should be asked for: %s", w.Body)
	}
}

func TestElevationOffRestoresOldBehaviour(t *testing.T) {
	s, _ := testServer(t)
	s.elevation = false
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "POST", "/api/vms", `{"name":"web","action":"start"}`, hdr, c); w.Code == 403 {
		t.Errorf("-no-elevation should not gate: %s", w.Body)
	}
}
