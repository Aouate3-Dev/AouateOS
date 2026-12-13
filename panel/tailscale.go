package main

import (
	"net/http"
	"strings"
	"time"
)

const tsTool = "/usr/sbin/aouateos-tailscale"

func (s *Server) handleTailscale(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(15*time.Second, tsTool, "status")
	res := map[string]any{"installed": false, "state": "", "ip": "", "name": ""}
	if err != nil {
		res["error"] = err.Error()
	}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			continue
		}
		switch k {
		case "installed":
			res[k] = v == "yes"
		case "state", "ip", "name":
			res[k] = strings.TrimSpace(v)
		}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleTailscaleAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "up":
		s.startJob(w, r, ss, "tailscale", "Connect to Tailscale", tsTool, "up")
	case "down", "logout":
		s.audit(ss, r, "tailscale "+in.Action)
		if out, err := s.cmd(60*time.Second, tsTool, in.Action); err != nil {
			fail(w, 500, strings.TrimSpace(out+" "+err.Error()))
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	default:
		fail(w, 400, "bad action")
	}
}
