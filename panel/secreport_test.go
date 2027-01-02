package main

import (
	"context"
	"strings"
	"testing"
)

func TestSecReportAPI(t *testing.T) {
	s, calls := testServer(t)
	inner := s.run
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		if name == secreportTool && len(args) == 1 && args[0] == "show" {
			return `{"host":"x","lynis":{"index":71}}`, nil
		}
		return inner(ctx, stdin, name, args...)
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/secreport", "", nil, nil); w.Code != 401 {
		t.Errorf("needs login: %d", w.Code)
	}
	if w := do(h, "POST", "/api/secreport", `{}`, nil, nil); w.Code != 401 {
		t.Errorf("run needs login: %d", w.Code)
	}
	w := do(h, "GET", "/api/secreport", "", nil, c)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"index":71`) {
		t.Errorf("report: %d %s", w.Code, w.Body.String())
	}
	*calls = nil
	if w := do(h, "POST", "/api/secreport", `{}`, hdr, c); w.Code != 200 || !strings.Contains(w.Body.String(), "job") {
		t.Errorf("run: %d %s", w.Code, w.Body.String())
	}
}
