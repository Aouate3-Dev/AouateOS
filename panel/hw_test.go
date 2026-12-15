package main

import (
	"strings"
	"testing"
)

func TestSettingsAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/settings", "", nil, c); w.Code != 200 {
		t.Errorf("status: %d", w.Code)
	}
	if w := do(h, "GET", "/api/settings", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	*calls = nil
	for name, body := range map[string]string{
		"unknown key":   `{"key":"hostname","value":"x"}`,
		"bad value":     `{"key":"sleep","value":"maybe"}`,
		"flag inject":   `{"key":"profile","value":"--help"}`,
		"shell inject":  `{"key":"lid","value":"ignore;reboot"}`,
		"empty":         `{}`,
		"wrong profile": `{"key":"profile","value":"turbo"}`,
	} {
		if w := do(h, "POST", "/api/settings", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	if len(*calls) != 0 {
		t.Errorf("rejected input still ran: %v", *calls)
	}
	if w := do(h, "POST", "/api/settings", `{"key":"sleep","value":"off"}`, hdr, c); w.Code != 200 {
		t.Errorf("set: %d", w.Code)
	}
	if got := snap(calls); !strings.Contains(got, "aouateos-hw set sleep off") {
		t.Errorf("expected call, got %q", got)
	}
	for _, body := range []string{`{"key":"laptop","value":"on"}`, `{"key":"chargelimit","value":"80"}`, `{"key":"wifisave","value":"on"}`, `{"key":"autoprofile","value":"off"}`} {
		if w := do(h, "POST", "/api/settings", body, hdr, c); w.Code != 200 {
			t.Errorf("%s: %d", body, w.Code)
		}
	}
	if w := do(h, "POST", "/api/settings", `{"key":"chargelimit","value":"20"}`, hdr, c); w.Code != 400 {
		t.Errorf("charge limit 20 should be rejected: %d", w.Code)
	}
	if got := snap(calls); !strings.Contains(got, "aouateos-hw set chargelimit 80") || !strings.Contains(got, "aouateos-hw set laptop on") {
		t.Errorf("expected new settings calls, got %q", got)
	}
	if w := do(h, "POST", "/api/settings/firmware", `{"action":"rm"}`, hdr, c); w.Code != 400 {
		t.Errorf("bad firmware action: %d", w.Code)
	}
}
