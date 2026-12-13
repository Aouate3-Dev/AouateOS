package main

import (
	"testing"
	"time"
)

func TestParseBackupLast(t *testing.T) {
	now := time.Date(2026, 12, 12, 12, 0, 0, 0, time.UTC)
	ok, age, known := parseBackupLast("OK 2026-12-12T02:00:00Z", now)
	if !ok || !known || age != 10*time.Hour {
		t.Errorf("got %v %v %v", ok, age, known)
	}
	if ok, _, known := parseBackupLast("FAILED 2026-12-11T02:00:00Z target offline", now); ok || !known {
		t.Error("failed run should be known and not ok")
	}
	if _, _, known := parseBackupLast("never", now); known {
		t.Error("garbage should be unknown")
	}
	if _, _, known := parseBackupLast("", now); known {
		t.Error("empty should be unknown")
	}
}

func TestHumanAge(t *testing.T) {
	for d, want := range map[time.Duration]string{30 * time.Minute: "30 minutes", 5 * time.Hour: "5 hours", 96 * time.Hour: "4 days"} {
		if got := humanAge(d); got != want {
			t.Errorf("%v: %q want %q", d, got, want)
		}
	}
}

func TestTargetSetRe(t *testing.T) {
	if !targetSetRe.MatchString("A=1\nTARGET=\"/mnt/usb\"\n") || targetSetRe.MatchString("TARGET=\"\"\n") || targetSetRe.MatchString("") {
		t.Error("TARGET detection wrong")
	}
}

func TestHealthAPI(t *testing.T) {
	s, _ := testServer(t)
	h := s.routes()
	if w := do(h, "GET", "/api/health", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	c, _ := login(t, h)
	w := do(h, "GET", "/api/health", "", nil, c)
	if w.Code != 200 || !contains(w.Body.String(), `"checklist"`) || !contains(w.Body.String(), `"items"`) {
		t.Errorf("health: %d %s", w.Code, w.Body.String())
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
