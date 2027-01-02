package main

import (
	"net/http"
	"strings"
	"time"
)

// Elevation: signing in lets you look around; changing anything (or opening a
// shell, a console or the file manager) needs the password again. A stolen
// cookie or a forged page can then read status but not change the system.

var elevationExempt = map[string]bool{
	"/api/logout":       true,
	"/api/elevate":      true,
	"/api/elevate/drop": true,
}

// Read-only requests that still hand out control or secrets.
var elevationSensitiveGET = []string{"/api/fm", "/api/terminal", "/api/vms/console/", "/api/files", "/api/screen/ws"}

func (s *Server) needsElevation(r *http.Request) bool {
	if !s.elevation || elevationExempt[r.URL.Path] {
		return false
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return true
	}
	for _, p := range elevationSensitiveGET {
		if r.URL.Path == p || strings.HasPrefix(r.URL.Path, p+"/") || (strings.HasSuffix(p, "/") && strings.HasPrefix(r.URL.Path, p)) {
			return true
		}
	}
	return false
}

// useElevation reports whether the session may change things right now, and
// keeps an active elevation alive (up to elevMax from when it began).
func (s *Server) useElevation(ss *session) bool {
	s.sess.mu.Lock()
	defer s.sess.mu.Unlock()
	now := time.Now()
	if !ss.elevated(now) {
		return false
	}
	next := now.Add(elevTTL)
	if limit := ss.ElevatedAt.Add(elevMax); next.After(limit) {
		next = limit
	}
	ss.ElevatedUntil = next
	return true
}

func (s *Server) handleElevate(w http.ResponseWriter, r *http.Request, ss *session) {
	ip := clientIP(r)
	if s.limiter.blocked(ip) {
		fail(w, http.StatusTooManyRequests, "too many failed attempts; try again in a few minutes")
		return
	}
	var in struct{ Password, Code string }
	if !readJSON(w, r, &in) {
		return
	}
	if !s.checkPW(ss.User, in.Password) {
		s.limiter.fail(ip)
		s.audit(ss, r, "elevation: wrong password")
		time.Sleep(700 * time.Millisecond)
		fail(w, http.StatusUnauthorized, "wrong password")
		return
	}
	if s.totp.enabled(ss.User) {
		if strings.TrimSpace(in.Code) == "" {
			writeJSON(w, 200, map[string]bool{"need2fa": true})
			return
		}
		if !s.totp.verify(ss.User, in.Code, time.Now()) {
			s.limiter.fail(ip)
			s.audit(ss, r, "elevation: wrong 2fa code")
			time.Sleep(700 * time.Millisecond)
			fail(w, http.StatusUnauthorized, "that code isn't right")
			return
		}
	}
	s.limiter.ok(ip)
	s.sess.mu.Lock()
	now := time.Now()
	ss.ElevatedAt, ss.ElevatedUntil = now, now.Add(elevTTL)
	until := ss.ElevatedUntil.Unix()
	s.sess.mu.Unlock()
	s.audit(ss, r, "elevated")
	writeJSON(w, 200, map[string]any{"elevated": true, "until": until})
}

func (s *Server) handleElevateDrop(w http.ResponseWriter, r *http.Request, ss *session) {
	s.sess.mu.Lock()
	ss.ElevatedAt, ss.ElevatedUntil = time.Time{}, time.Time{}
	s.sess.mu.Unlock()
	s.audit(ss, r, "elevation dropped")
	writeJSON(w, 200, map[string]bool{"elevated": false})
}
