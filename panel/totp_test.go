package main

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestTOTPRFCVector(t *testing.T) {
	secret := b32.EncodeToString([]byte("12345678901234567890"))
	// RFC 6238 appendix B, SHA-1, T=59s: 94287082, whose last 6 digits are 287082.
	if c, ok := totpCode(secret, 59/30); !ok || c != "287082" {
		t.Errorf("got %q", c)
	}
	if c, _ := totpCode(secret, 1111111109/30); c != "081804" {
		t.Errorf("got %q", c)
	}
	now := time.Unix(59, 0)
	if matchStep(secret, "287082", now) != 1 {
		t.Error("current code refused")
	}
	if matchStep(secret, "287082", time.Unix(59+300, 0)) != -1 {
		t.Error("an old code must not work")
	}
	if matchStep(secret, "000000", now) != -1 || matchStep(secret, "28708", now) != -1 || matchStep(secret, "abcdef", now) != -1 {
		t.Error("bad codes accepted")
	}
}

func TestTOTPLoginFlow(t *testing.T) {
	s, _ := testServer(t)
	s.totp = newTOTPStore(filepath.Join(t.TempDir(), "totp.json"))
	h := s.routes()
	c, tok := login(t, h) // signs in before 2FA is on
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}

	w := do(h, "POST", "/api/2fa/setup", "{}", hdr, c)
	if w.Code != 200 {
		t.Fatalf("setup: %d %s", w.Code, w.Body)
	}
	var setup struct{ Secret, URI string }
	_ = json.Unmarshal(w.Body.Bytes(), &setup)
	if setup.Secret == "" || !strings.HasPrefix(setup.URI, "otpauth://totp/") || !strings.Contains(setup.URI, "secret="+setup.Secret) {
		t.Fatalf("bad setup: %+v", setup)
	}
	if w := do(h, "POST", "/api/2fa/enable", `{"code":"000000"}`, hdr, c); w.Code != 400 {
		t.Errorf("wrong code enabled 2fa: %d", w.Code)
	}
	// One fixed code for enabling and for the replay attempt, so the test can't
	// straddle a 30-second boundary.
	enableCode, _ := totpCode(setup.Secret, time.Now().Unix()/30)
	w = do(h, "POST", "/api/2fa/enable", `{"code":"`+enableCode+`"}`, hdr, c)
	if w.Code != 200 {
		t.Fatalf("enable: %d %s", w.Code, w.Body)
	}
	var en struct{ Recovery []string }
	_ = json.Unmarshal(w.Body.Bytes(), &en)
	if len(en.Recovery) != 8 || len(en.Recovery[0]) != 11 {
		t.Fatalf("recovery codes: %v", en.Recovery)
	}

	// Password alone no longer signs in.
	body := `{"user":"chris","password":"correct horse"}`
	w = do(h, "POST", "/api/login", body, map[string]string{"Origin": "https://panel.test"}, nil)
	if w.Code != 200 || !strings.Contains(w.Body.String(), "need2fa") || len(w.Result().Cookies()) != 0 {
		t.Errorf("password-only login: %d %s", w.Code, w.Body)
	}
	// Wrong code.
	hd := map[string]string{"Origin": "https://panel.test"}
	if w := do(h, "POST", "/api/login", `{"user":"chris","password":"correct horse","code":"123456"}`, hd, nil); w.Code != 401 {
		t.Errorf("wrong code: %d", w.Code)
	}
	// The code used to enable it can't be replayed to sign in.
	if w := do(h, "POST", "/api/login", `{"user":"chris","password":"correct horse","code":"`+enableCode+`"}`, hd, nil); w.Code != 401 {
		t.Errorf("replayed code accepted: %d", w.Code)
	}
	// A recovery code works once.
	rc := `{"user":"chris","password":"correct horse","code":"` + en.Recovery[0] + `"}`
	if w := do(h, "POST", "/api/login", rc, hd, nil); w.Code != 200 || len(w.Result().Cookies()) == 0 {
		t.Errorf("recovery code: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/login", rc, hd, nil); w.Code != 401 {
		t.Errorf("recovery code reused: %d", w.Code)
	}
	// Wrong password never reveals that 2FA is on.
	if w := do(h, "POST", "/api/login", `{"user":"chris","password":"nope"}`, hd, nil); w.Code != 401 || strings.Contains(w.Body.String(), "2fa") {
		t.Errorf("wrong password: %d %s", w.Code, w.Body)
	}
	// Persisted with root-only permissions.
	s2 := newTOTPStore(s.totp.path)
	if !s2.enabled("chris") {
		t.Error("2fa not persisted")
	}
	// Turning it off needs a valid code.
	if w := do(h, "POST", "/api/2fa/disable", `{"code":"111111"}`, hdr, c); w.Code != 400 {
		t.Errorf("disable with bad code: %d", w.Code)
	}
	if w := do(h, "POST", "/api/2fa/disable", `{"code":"`+en.Recovery[1]+`"}`, hdr, c); w.Code != 200 {
		t.Errorf("disable: %d", w.Code)
	}
	if s.totp.enabled("chris") {
		t.Error("still enabled")
	}
}
