package main

import (
	"context"
	"strings"
	"testing"
	"time"
)

func TestKernelAPI(t *testing.T) {
	s, calls := testServer(t)
	base := s.run
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		_, _ = base(ctx, stdin, name, args...)
		if name == kernelTool {
			return "running=6.12.121+deb13-rt-amd64\nrunning_flavour=rt\nchosen=auto\nstandard_installed=no\nrt_installed=yes\n", nil
		}
		return "", nil
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	w := do(h, "GET", "/api/kernel", "", nil, c)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"running_flavour":"rt"`) || !strings.Contains(w.Body.String(), `"standard_installed":"no"`) {
		t.Fatalf("status: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/kernel", `{"flavour":"standard"}`, hdr, c); w.Code != 200 {
		t.Fatalf("set: %d %s", w.Code, w.Body)
	}
	for i := 0; i < 100 && !strings.Contains(snap(calls), kernelTool+" set standard"); i++ {
		time.Sleep(20 * time.Millisecond) // the job starts in the background
	}
	if !strings.Contains(snap(calls), kernelTool+" set standard") {
		t.Errorf("tool not run:\n%s", snap(calls))
	}
	// The first job is recorded as running until it finishes; give it a moment before the next one.
	for i := 0; i < 100; i++ {
		w = do(h, "POST", "/api/kernel", `{"flavour":"xanmod"}`, hdr, c)
		if w.Code != 409 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if w.Code != 200 {
		t.Errorf("xanmod: %d %s", w.Code, w.Body)
	}
	for _, b := range []string{`{"flavour":"x;y"}`, `{"flavour":""}`} {
		if w := do(h, "POST", "/api/kernel", b, hdr, c); w.Code != 400 {
			t.Errorf("%s: %d", b, w.Code)
		}
	}
}

func TestPerfAPI(t *testing.T) {
	s, calls := testServer(t)
	base := s.run
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		_, _ = base(ctx, stdin, name, args...)
		if name == perfTool && len(args) > 0 && args[0] == "status" {
			return "state=on\ncongestion=bbr\nqdisc=fq\nthp=madvise\nio_nvme0n1=none\n", nil
		}
		return "", nil
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	if w := do(h, "GET", "/api/perf", "", nil, c); w.Code != 200 || !strings.Contains(w.Body.String(), `"congestion":"bbr"`) {
		t.Fatalf("status: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/perf", `{"state":"off"}`, hdr, c); w.Code != 200 || !strings.Contains(snap(calls), perfTool+" off") {
		t.Fatalf("off: %d\n%s", w.Code, snap(calls))
	}
	if w := do(h, "POST", "/api/perf", `{"state":"x"}`, hdr, c); w.Code != 400 {
		t.Errorf("bad state: %d", w.Code)
	}
}
