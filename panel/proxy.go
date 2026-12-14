package main

import (
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"
)

// Friendly HTTPS names (Caddy). /usr/sbin/aouateos-proxy does the work.

const proxyTool = "/usr/sbin/aouateos-proxy"

var (
	proxyNameRe   = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$`)
	proxyDomainRe = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$`)
	proxyEmailRe  = regexp.MustCompile(`^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,200}\.[A-Za-z]{2,}$`)
	proxyTargetRe = regexp.MustCompile(`^(https?://)?[A-Za-z0-9.-]{1,253}:[0-9]{1,5}$`)
)

type proxyRoute struct {
	Name   string `json:"name"`
	Target string `json:"target"`
	URL    string `json:"url"`
}

func parseProxyRoutes(out string) []proxyRoute {
	rs := []proxyRoute{}
	for _, l := range strings.Split(out, "\n") {
		f := strings.SplitN(l, "|", 3)
		if len(f) == 3 && proxyNameRe.MatchString(f[0]) {
			rs = append(rs, proxyRoute{Name: f[0], Target: f[1], URL: f[2]})
		}
	}
	return rs
}

func (s *Server) handleProxy(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{"enabled": false, "installed": false, "domain": "", "mode": "lan", "email": "", "ca": false, "routes": []proxyRoute{}}
	out, err := s.cmd(10*time.Second, proxyTool, "status")
	if err != nil {
		res["error"] = err.Error()
		writeJSON(w, 200, res)
		return
	}
	for _, l := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(l, "="); ok {
			switch k {
			case "enabled", "installed", "ca":
				res[k] = v == "yes"
			case "domain", "mode", "email":
				res[k] = v
			}
		}
	}
	if lst, err := s.cmd(10*time.Second, proxyTool, "list"); err == nil {
		res["routes"] = parseProxyRoutes(lst)
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleProxyAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, Name, Target, Domain, Email string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "enable", "disable":
		s.audit(ss, r, "web names "+in.Action)
		// The panel itself restarts, so this runs detached after a short delay.
		if _, err := s.cmd(20*time.Second, proxyTool, in.Action, "--detach"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "public":
		if !proxyDomainRe.MatchString(in.Domain) || !proxyEmailRe.MatchString(in.Email) {
			fail(w, 400, "Enter a real domain name (for example home.example.com) and your email address")
			return
		}
		s.audit(ss, r, "web names public "+in.Domain)
		if _, err := s.cmd(120*time.Second, proxyTool, "public", in.Domain, in.Email); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "lan":
		s.audit(ss, r, "web names back to private")
		if _, err := s.cmd(120*time.Second, proxyTool, "lan"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "add":
		if !proxyNameRe.MatchString(in.Name) || in.Name == "panel" {
			fail(w, 400, "name: lowercase letters, digits and dashes (for example plex)")
			return
		}
		if !proxyTargetRe.MatchString(in.Target) {
			fail(w, 400, "target should look like 127.0.0.1:32400 or https://host:8443")
			return
		}
		s.audit(ss, r, "web names add "+in.Name)
		if _, err := s.cmd(60*time.Second, proxyTool, "add", in.Name, in.Target); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "remove":
		if !proxyNameRe.MatchString(in.Name) {
			fail(w, 400, "bad name")
			return
		}
		s.audit(ss, r, "web names remove "+in.Name)
		if _, err := s.cmd(60*time.Second, proxyTool, "remove", in.Name); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	default:
		fail(w, 400, "unknown action")
	}
}

// handleProxyCA hands out the public root certificate of the private CA so
// browsers and phones can trust the https names.
func (s *Server) handleProxyCA(w http.ResponseWriter, r *http.Request, ss *session) {
	b, err := os.ReadFile(s.caRoot)
	if err != nil {
		fail(w, 404, "the certificate doesn't exist yet. Turn on web names and open one of them once")
		return
	}
	w.Header().Set("Content-Type", "application/x-x509-ca-cert")
	w.Header().Set("Content-Disposition", `attachment; filename="aouateos-root-ca.crt"`)
	_, _ = w.Write(b)
}
