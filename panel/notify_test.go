package main

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
)

func TestNotifyWebhookAndMail(t *testing.T) {
	s, calls := testServer(t)
	inner := s.run
	var stdins []string
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		if name == mailTool && len(args) == 1 && args[0] == "set" {
			stdins = append(stdins, stdin)
		}
		if name == mailTool && len(args) == 1 && args[0] == "status" {
			return `{"configured": true, "host": "smtp.example.com", "password": "leak", "to": ["a@b.co"]}`, nil
		}
		return inner(ctx, stdin, name, args...)
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	*calls = nil
	if w := do(h, "POST", "/api/notify", `{"action":"webhook","url":"https://x.example/a b"}`, hdr, c); w.Code != 400 || len(*calls) != 0 {
		t.Errorf("bad webhook: %d %v", w.Code, *calls)
	}
	if w := do(h, "POST", "/api/notify", `{"action":"webhook","url":"https://hooks.example.com/t"}`, hdr, c); w.Code != 200 || !strings.Contains(snap(calls), "--webhook https://hooks.example.com/t") {
		t.Errorf("webhook: %d %v", w.Code, snap(calls))
	}
	*calls = nil
	if w := do(h, "POST", "/api/notify", `{"action":"webhook","url":""}`, hdr, c); w.Code != 200 || !strings.Contains(snap(calls), "--webhook off") {
		t.Errorf("webhook off: %d %v", w.Code, snap(calls))
	}
	*calls = nil
	body := `{"action":"mail-set","host":"smtp.example.com","port":587,"security":"starttls","user":"me@example.com","password":"hunter2-pw","from":"a@example.com","to":"me@example.com"}`
	if w := do(h, "POST", "/api/notify", body, hdr, c); w.Code != 200 {
		t.Fatalf("mail-set: %d %s", w.Code, w.Body.String())
	}
	if strings.Contains(snap(calls), "hunter2-pw") || len(stdins) != 1 {
		t.Errorf("the password must go on stdin only: calls=%q stdins=%d", snap(calls), len(stdins))
	}
	var sent map[string]any
	if err := json.Unmarshal([]byte(stdins[0]), &sent); err != nil || sent["password"] != "hunter2-pw" || sent["host"] != "smtp.example.com" {
		t.Errorf("stdin json: %v %v", err, stdins[0])
	}
	w := do(h, "GET", "/api/notify", "", nil, c)
	if w.Code != 200 || strings.Contains(w.Body.String(), "leak") || !strings.Contains(w.Body.String(), "smtp.example.com") {
		t.Errorf("status must not carry the password: %d %s", w.Code, w.Body.String())
	}
	for _, a := range []string{"mail-test", "mail-off"} {
		if w := do(h, "POST", "/api/notify", `{"action":"`+a+`"}`, hdr, c); w.Code != 200 {
			t.Errorf("%s: %d", a, w.Code)
		}
	}
}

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
