package main

import (
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestParseSources(t *testing.T) {
	out := "format=deb822\ncomponents=main contrib non-free-firmware\nmirror=https://deb.debian.org/debian\nbackports=off\nsource=tailscale.sources|yes|https://pkgs.tailscale.com/stable/debian\nsource=example.list|no|https://pkg.example.org/apt\n"
	r := parseSources(out)
	if r["format"] != "deb822" || r["mirror"] != "https://deb.debian.org/debian" {
		t.Fatalf("parse: %v", r)
	}
	if c := r["components"].([]string); len(c) != 3 || c[1] != "contrib" {
		t.Errorf("components: %v", c)
	}
	srcs := r["sources"].([]sourceEntry)
	if len(srcs) != 2 || !srcs[0].Enabled || srcs[1].Enabled || srcs[1].Name != "example.list" {
		t.Errorf("sources: %v", srcs)
	}
	if e := parseSources(""); e["format"] != "none" {
		t.Errorf("empty output: %v", e)
	}
}

func TestSourcesAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/sources", "", nil, c); w.Code != 200 {
		t.Errorf("status: %d", w.Code)
	}
	if w := do(h, "GET", "/api/sources", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	*calls = nil
	for name, body := range map[string]string{
		"empty":            `{}`,
		"unknown action":   `{"action":"add","value":"deb http://evil"}`,
		"main component":   `{"action":"component","name":"main","value":"off"}`,
		"flag as name":     `{"action":"component","name":"--help","value":"on"}`,
		"bad on/off":       `{"action":"component","name":"contrib","value":"maybe"}`,
		"file mirror":      `{"action":"mirror","value":"file:///etc"}`,
		"shell in mirror":  `{"action":"mirror","value":"http://x/$(id)"}`,
		"space in mirror":  `{"action":"mirror","value":"http://a b/debian"}`,
		"path in source":   `{"action":"source","name":"../debian.sources","value":"off"}`,
		"flag as source":   `{"action":"source","name":"-rf.list","value":"off"}`,
		"odd extension":    `{"action":"source","name":"x.conf","value":"off"}`,
		"backports not ok": `{"action":"backports","value":"1"}`,
	} {
		if w := do(h, "POST", "/api/sources", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	if len(*calls) != 0 {
		t.Errorf("rejected input still ran: %v", *calls)
	}
	for _, body := range []string{
		`{"action":"component","name":"non-free","value":"off"}`,
		`{"action":"mirror","value":"https://mirror.example.org/debian"}`,
		`{"action":"mirror","value":"default"}`,
		`{"action":"backports","value":"on"}`,
		`{"action":"source","name":"tailscale.sources","value":"off"}`,
		`{"action":"convert"}`,
		`{"action":"refresh"}`,
	} {
		// One job of a kind runs at a time, so wait for the previous one.
		var w *httptest.ResponseRecorder
		for i := 0; i < 200; i++ {
			if w = do(h, "POST", "/api/sources", body, hdr, c); w.Code != 409 {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		if w.Code != 200 {
			t.Errorf("%s: %d", body, w.Code)
		}
	}
	if got := snap(calls); !strings.Contains(got, "aouateos-sources component non-free off") || !strings.Contains(got, "aouateos-sources source tailscale.sources off") {
		t.Errorf("expected tool calls, got %q", got)
	}
}
