package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSupportBundle(t *testing.T) {
	s, calls := testServer(t)
	inner := s.run
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		if name == supportTool && len(args) == 2 && args[0] == "--out" {
			_ = os.WriteFile(filepath.Join(args[1], "aouateos-support-test-1.tar.gz"), []byte("BUNDLE"), 0o600)
			return "ok", nil
		}
		return inner(ctx, stdin, name, args...)
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "POST", "/api/support", `{}`, nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	*calls = nil
	w := do(h, "POST", "/api/support", `{}`, hdr, c)
	if w.Code != 200 || w.Body.String() != "BUNDLE" || !strings.Contains(w.Header().Get("Content-Disposition"), "aouateos-support-test-1.tar.gz") {
		t.Fatalf("support: %d %q %q", w.Code, w.Body.String(), w.Header().Get("Content-Disposition"))
	}
}
