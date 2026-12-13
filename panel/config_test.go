package main

import (
	"bytes"
	"context"
	"mime/multipart"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

func TestConfigPassphrase(t *testing.T) {
	for p, want := range map[string]bool{"short": false, "long enough pass": true, "has\nnewline1": false, strings.Repeat("a", 201): false, "tab\tinside!": false} {
		if validConfigPass(p) != want {
			t.Errorf("%q: want %v", p, want)
		}
	}
}

func TestConfigAPI(t *testing.T) {
	s, calls := testServer(t)
	inner := s.run
	var stdins []string
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		if name == configTool && len(args) == 2 && args[0] == "export" {
			_ = os.WriteFile(args[1], []byte("ENCRYPTED"), 0o600)
		}
		if name == configTool {
			stdins = append(stdins, stdin)
		}
		return inner(ctx, stdin, name, args...)
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "POST", "/api/config/export", `{"passphrase":"long enough pass"}`, nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	*calls = nil
	if w := do(h, "POST", "/api/config/export", `{"passphrase":"short"}`, hdr, c); w.Code != 400 {
		t.Errorf("short passphrase: %d", w.Code)
	}
	if len(*calls) != 0 {
		t.Errorf("rejected input still ran: %v", *calls)
	}
	w := do(h, "POST", "/api/config/export", `{"passphrase":"long enough pass"}`, hdr, c)
	if w.Code != 200 || w.Body.String() != "ENCRYPTED" || !strings.Contains(w.Header().Get("Content-Disposition"), "attachment") {
		t.Fatalf("export: %d %q", w.Code, w.Body.String())
	}
	got := snap(calls)
	if strings.Contains(got, "long enough pass") || len(stdins) != 1 || stdins[0] != "long enough pass\n" {
		t.Errorf("passphrase must go on stdin only: calls=%q stdins=%q", got, stdins)
	}

	upload := func(pass string, withFile bool) *httptest.ResponseRecorder {
		var b bytes.Buffer
		mw := multipart.NewWriter(&b)
		_ = mw.WriteField("passphrase", pass)
		if withFile {
			fw, _ := mw.CreateFormFile("file", "x.aoc")
			_, _ = fw.Write([]byte("data"))
		}
		_ = mw.Close()
		req := httptest.NewRequest("POST", "/api/config/import", &b)
		req.Host = "panel.test"
		req.RemoteAddr = "192.168.1.10:5555"
		req.Header.Set("Content-Type", mw.FormDataContentType())
		req.Header.Set("X-CSRF-Token", tok)
		req.Header.Set("Origin", "https://panel.test")
		req.AddCookie(c)
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec
	}
	*calls = nil
	if w := upload("short", true); w.Code != 400 {
		t.Errorf("import short passphrase: %d", w.Code)
	}
	if w := upload("long enough pass", false); w.Code != 400 {
		t.Errorf("import without a file: %d", w.Code)
	}
	if len(*calls) != 0 {
		t.Errorf("rejected import still ran: %v", *calls)
	}
	if w := upload("long enough pass", true); w.Code != 200 {
		t.Errorf("import: %d %s", w.Code, w.Body.String())
	}
	if got := snap(calls); !strings.Contains(got, "aouateos-config import ") || strings.Contains(got, "long enough pass") {
		t.Errorf("import call: %q", got)
	}
}
