package main

import "testing"

func TestNotifyAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/notify", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	*calls = nil
	for name, body := range map[string]string{
		"flag url":   `{"action":"enable","url":"--help"}`,
		"scheme":     `{"action":"enable","url":"ftp://x.example/t"}`,
		"quote":      `{"action":"enable","url":"https://x.example/a\"b"}`,
		"space":      `{"action":"enable","url":"https://x.example/a b"}`,
		"bad kind":   `{"action":"mute","mute":["backup","rm"]}`,
		"bad action": `{"action":"explode"}`,
	} {
		if w := do(h, "POST", "/api/notify", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	if len(*calls) != 0 {
		t.Errorf("rejected input still ran: %v", *calls)
	}
	for _, body := range []string{`{"action":"enable"}`, `{"action":"enable","url":"https://ntfy.example.com/my-topic"}`, `{"action":"mute","mute":["backup","disk"]}`, `{"action":"mute","mute":[]}`, `{"action":"off"}`, `{"action":"test"}`} {
		if w := do(h, "POST", "/api/notify", body, hdr, c); w.Code != 200 {
			t.Errorf("%s: %d", body, w.Code)
		}
	}
}

func TestTailscaleAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/tailscale", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	if w := do(h, "GET", "/api/tailscale", "", nil, c); w.Code != 200 {
		t.Errorf("status: %d", w.Code)
	}
	*calls = nil
	if w := do(h, "POST", "/api/tailscale", `{"action":"rm -rf"}`, hdr, c); w.Code != 400 || len(*calls) != 0 {
		t.Errorf("bad action: %d %v", w.Code, *calls)
	}
	if w := do(h, "POST", "/api/tailscale", `{"action":"down"}`, hdr, c); w.Code != 200 {
		t.Errorf("down: %d", w.Code)
	}
}
