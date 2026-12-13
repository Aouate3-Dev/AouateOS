package main

import (
	"strings"
	"testing"
)

func TestParseUpgradable(t *testing.T) {
	out := `Listing...
openssl/stable-security 3.5.1-1 amd64 [upgradable from: 3.5.0-1]
nano/stable 8.4-1 amd64 [upgradable from: 8.3-1]
`
	pk := parseUpgradable(out)
	if len(pk) != 2 || pk[0].Name != "nano" || pk[0].Security || pk[1].Name != "openssl" || !pk[1].Security || pk[1].Old != "3.5.0-1" {
		t.Errorf("unexpected: %+v", pk)
	}
}

func TestUpdatesAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/updates", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	w := do(h, "GET", "/api/updates", "", nil, c)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"mode":"security"`) {
		t.Errorf("get: %d %s", w.Code, w.Body.String())
	}
	*calls = nil
	for name, body := range map[string]string{
		"bad action":  `{"action":"rm"}`,
		"unknown key": `{"action":"set","key":"hostname","value":"x"}`,
		"bad mode":    `{"action":"set","key":"mode","value":"everything"}`,
		"inject":      `{"action":"set","key":"reboot","value":"on;reboot"}`,
		"flag":        `{"action":"set","key":"mode","value":"--help"}`,
		"time length": `{"action":"set","key":"reboottime","value":"4am"}`,
	} {
		if w := do(h, "POST", "/api/updates", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	if len(*calls) != 0 {
		t.Errorf("rejected input still ran: %v", *calls)
	}
	if w := do(h, "POST", "/api/updates", `{"action":"set","key":"mode","value":"all"}`, hdr, c); w.Code != 200 {
		t.Errorf("set: %d", w.Code)
	}
	if got := snap(calls); !strings.Contains(got, "aouateos-update set mode all") {
		t.Errorf("expected call, got %q", got)
	}
	if w := do(h, "POST", "/api/updates", `{"action":"apps"}`, hdr, c); w.Code != 200 {
		t.Errorf("apps job: %d", w.Code)
	}
}
