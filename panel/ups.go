package main

import (
	"net/http"
	"strings"
	"time"
)

const upsTool = "/usr/sbin/aouateos-ups"

func (s *Server) handleUPS(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{"installed": false, "configured": false, "reachable": false, "readings": map[string]string{}}
	out, err := s.cmd(15*time.Second, upsTool, "status")
	if err != nil {
		res["error"] = err.Error()
		writeJSON(w, 200, res)
		return
	}
	readings := map[string]string{}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			continue
		}
		switch k {
		case "installed", "configured", "reachable":
			res[k] = v == "yes"
		case "ups.status", "battery.charge", "battery.runtime", "ups.load", "ups.model", "ups.mfr", "input.voltage", "battery.voltage":
			readings[k] = v
		}
	}
	res["readings"] = readings
	writeJSON(w, 200, res)
}

func (s *Server) handleUPSAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "setup":
		s.startJob(w, r, ss, "ups", "Set up UPS monitoring", upsTool, "setup")
	case "disable":
		s.audit(ss, r, "ups disable")
		if _, err := s.cmd(60*time.Second, upsTool, "disable"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	default:
		fail(w, 400, "bad action")
	}
}
