package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base32"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// Two-factor sign-in with authenticator apps (TOTP, RFC 6238), plus one-time
// recovery codes. Standard library only.

const totpFile = "/var/lib/aouateos/totp.json"

type totpUser struct {
	Secret   string   `json:"secret,omitempty"`  // base32, active
	Pending  string   `json:"pending,omitempty"` // base32, being set up
	Enabled  bool     `json:"enabled"`
	LastStep int64    `json:"lastStep"`
	Recovery []string `json:"recovery,omitempty"` // sha256 hex of unused codes
}

type totpStore struct {
	mu    sync.Mutex
	path  string
	users map[string]*totpUser
}

func newTOTPStore(path string) *totpStore {
	t := &totpStore{path: path, users: map[string]*totpUser{}}
	if b, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(b, &t.users)
	}
	if t.users == nil {
		t.users = map[string]*totpUser{}
	}
	return t
}

func (t *totpStore) saveLocked() error {
	b, err := json.Marshal(t.users)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(t.path), 0o700); err != nil {
		return err
	}
	tmp := t.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, t.path)
}

var b32 = base32.StdEncoding.WithPadding(base32.NoPadding)

func newSecret() string {
	b := make([]byte, 20)
	_, _ = rand.Read(b)
	return b32.EncodeToString(b)
}

func totpCode(secret string, step int64) (string, bool) {
	key, err := b32.DecodeString(strings.ToUpper(secret))
	if err != nil {
		return "", false
	}
	var msg [8]byte
	binary.BigEndian.PutUint64(msg[:], uint64(step))
	m := hmac.New(sha1.New, key)
	m.Write(msg[:])
	sum := m.Sum(nil)
	off := sum[len(sum)-1] & 0x0f
	n := (uint32(sum[off]&0x7f) << 24) | uint32(sum[off+1])<<16 | uint32(sum[off+2])<<8 | uint32(sum[off+3])
	return fmt.Sprintf("%06d", n%1000000), true
}

// matchStep returns the step whose code equals the input (one step of clock
// drift either way), or -1.
func matchStep(secret, code string, now time.Time) int64 {
	code = strings.ReplaceAll(strings.TrimSpace(code), " ", "")
	if len(code) != 6 {
		return -1
	}
	cur := now.Unix() / 30
	found := int64(-1)
	for d := int64(-1); d <= 1; d++ {
		c, ok := totpCode(secret, cur+d)
		if ok && subtle.ConstantTimeCompare([]byte(c), []byte(code)) == 1 {
			found = cur + d
		}
	}
	return found
}

const recoveryAlphabet = "abcdefghjkmnpqrstuvwxyz23456789"

func newRecoveryCodes(n int) (plain, hashed []string) {
	for i := 0; i < n; i++ {
		b := make([]byte, 10)
		_, _ = rand.Read(b)
		var sb strings.Builder
		for j, x := range b {
			if j == 5 {
				sb.WriteByte('-')
			}
			sb.WriteByte(recoveryAlphabet[int(x)%len(recoveryAlphabet)])
		}
		c := sb.String()
		plain = append(plain, c)
		hashed = append(hashed, hashRecovery(c))
	}
	return
}

func hashRecovery(c string) string {
	c = strings.ToLower(strings.ReplaceAll(strings.TrimSpace(c), "-", ""))
	h := sha256.Sum256([]byte(c))
	return hex.EncodeToString(h[:])
}

func (t *totpStore) enabled(user string) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	u := t.users[user]
	return u != nil && u.Enabled
}

// verify checks an authenticator code or a recovery code for an enabled user.
// A code that was already used (same or older time step) is refused.
func (t *totpStore) verify(user, code string, now time.Time) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	u := t.users[user]
	if u == nil || !u.Enabled {
		return false
	}
	if step := matchStep(u.Secret, code, now); step > u.LastStep {
		u.LastStep = step
		_ = t.saveLocked()
		return true
	}
	h := hashRecovery(code)
	for i, r := range u.Recovery {
		if subtle.ConstantTimeCompare([]byte(r), []byte(h)) == 1 {
			u.Recovery = append(u.Recovery[:i], u.Recovery[i+1:]...)
			_ = t.saveLocked()
			return true
		}
	}
	return false
}

// ---- API ----

func (s *Server) handle2FAStatus(w http.ResponseWriter, r *http.Request, ss *session) {
	s.totp.mu.Lock()
	defer s.totp.mu.Unlock()
	u := s.totp.users[ss.User]
	res := map[string]any{"enabled": false, "recoveryLeft": 0}
	if u != nil && u.Enabled {
		res["enabled"], res["recoveryLeft"] = true, len(u.Recovery)
	}
	writeJSON(w, 200, res)
}

func (s *Server) handle2FASetup(w http.ResponseWriter, r *http.Request, ss *session) {
	s.totp.mu.Lock()
	defer s.totp.mu.Unlock()
	u := s.totp.users[ss.User]
	if u != nil && u.Enabled {
		fail(w, 409, "two-factor sign-in is already on; turn it off first to set up a new device")
		return
	}
	if u == nil {
		u = &totpUser{}
		s.totp.users[ss.User] = u
	}
	u.Pending = newSecret()
	if err := s.totp.saveLocked(); err != nil {
		fail(w, 500, "couldn't save")
		return
	}
	host, _ := os.Hostname()
	uri := "otpauth://totp/" + url.PathEscape("AouateOS "+host+":"+ss.User) + "?secret=" + u.Pending + "&issuer=" + url.QueryEscape("AouateOS "+host) + "&algorithm=SHA1&digits=6&period=30"
	// A QR code is easier than typing the key; fine without it if qrencode is missing.
	qr, _ := s.cmdIn(20*time.Second, uri, "qrencode", "-t", "SVG", "-o", "-", "-m", "2")
	writeJSON(w, 200, map[string]string{"secret": u.Pending, "uri": uri, "qr": qr})
}

func (s *Server) handle2FAEnable(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Code string }
	if !readJSON(w, r, &in) {
		return
	}
	s.totp.mu.Lock()
	defer s.totp.mu.Unlock()
	u := s.totp.users[ss.User]
	if u == nil || u.Pending == "" {
		fail(w, 409, "start the setup first")
		return
	}
	step := matchStep(u.Pending, in.Code, time.Now())
	if step < 0 {
		fail(w, 400, "that code isn't right. Check the code in your app and that your phone's clock is correct")
		return
	}
	plain, hashed := newRecoveryCodes(8)
	u.Secret, u.Pending, u.Enabled, u.LastStep, u.Recovery = u.Pending, "", true, step, hashed
	if err := s.totp.saveLocked(); err != nil {
		fail(w, 500, "couldn't save")
		return
	}
	s.audit(ss, r, "2fa enabled")
	writeJSON(w, 200, map[string]any{"ok": true, "recovery": plain})
}

func (s *Server) handle2FADisable(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Code string }
	if !readJSON(w, r, &in) {
		return
	}
	if !s.totp.verify(ss.User, in.Code, time.Now()) {
		fail(w, 400, "that code isn't right")
		return
	}
	s.totp.mu.Lock()
	delete(s.totp.users, ss.User)
	_ = s.totp.saveLocked()
	s.totp.mu.Unlock()
	s.audit(ss, r, "2fa disabled")
	writeJSON(w, 200, map[string]bool{"ok": true})
}
