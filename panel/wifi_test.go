package main

import (
	"strings"
	"testing"
)

func TestWifiValidation(t *testing.T) {
	for _, ok := range []string{"Home", "My Net; 5G", "ünï", strings.Repeat("a", 32)} {
		if !validSSID(ok) {
			t.Errorf("%q should be valid", ok)
		}
	}
	for _, bad := range []string{"", strings.Repeat("a", 33), "a\nb", "a\x00b", "\x7f"} {
		if validSSID(bad) {
			t.Errorf("%q should be invalid", bad)
		}
	}
	for _, ok := range []string{"", "12345678", strings.Repeat("f", 64), strings.Repeat("x", 63)} {
		if !validWifiPass(ok) {
			t.Errorf("password %q should be valid", ok)
		}
	}
	for _, bad := range []string{"short", "has\nnewline1", strings.Repeat("z", 64), strings.Repeat("x", 65)} {
		if validWifiPass(bad) {
			t.Errorf("password %q should be invalid", bad)
		}
	}
}

func TestWifiAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/wifi", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	if w := do(h, "GET", "/api/wifi", "", nil, c); w.Code != 200 {
		t.Errorf("status: %d", w.Code)
	}
	*calls = nil
	for name, body := range map[string]string{
		"bad ssid":     `{"ssid":"a\nb","password":"12345678"}`,
		"empty ssid":   `{"ssid":"","password":"12345678"}`,
		"short pass":   `{"ssid":"Home","password":"abc"}`,
		"newline pass": `{"ssid":"Home","password":"12345678\nroot"}`,
	} {
		if w := do(h, "POST", "/api/wifi/connect", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	if len(*calls) != 0 {
		t.Errorf("rejected input still ran: %v", *calls)
	}
	if w := do(h, "POST", "/api/wifi/connect", `{"ssid":"Home","password":"12345678"}`, hdr, c); w.Code != 200 {
		t.Errorf("connect: %d", w.Code)
	}
	if w := do(h, "POST", "/api/wifi/forget", `{"ssid":"a\u0000"}`, hdr, c); w.Code != 400 {
		t.Errorf("forget bad ssid: %d", w.Code)
	}
}
