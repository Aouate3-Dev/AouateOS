package main

import (
	"net/http"
	"strings"
	"time"
)

const hwTool = "/usr/sbin/aouateos-hw"

// hwValues lists what each setting accepts; the tool checks again.
var hwValues = map[string][]string{
	"sleep":       {"on", "off"},
	"lid":         {"ignore", "suspend"},
	"powerkey":    {"poweroff", "suspend", "ignore", "tune", "tune-poweroff"},
	"tablet":      {"on", "off"},
	"profile":     {"power-saver", "balanced", "performance"},
	"bluetooth":   {"on", "off"},
	"printing":    {"on", "off"},
	"laptop":      {"on", "off"},
	"autoprofile": {"on", "off"},
	"wifisave":    {"on", "off"},
	"chargelimit": {"off", "60", "70", "80", "90"},
}

func (s *Server) handleSettings(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(15*time.Second, hwTool, "status")
	res := map[string]string{}
	for _, l := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(l, "="); ok {
			res[k] = v
		}
	}
	body := map[string]any{"values": res}
	if err != nil {
		body["error"] = err.Error()
	}
	writeJSON(w, 200, body)
}

func (s *Server) handleSettingsSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Key, Value string }
	if !readJSON(w, r, &in) {
		return
	}
	ok := false
	for _, v := range hwValues[in.Key] {
		ok = ok || v == in.Value
	}
	if !ok {
		fail(w, 400, "unknown setting or value")
		return
	}
	// Installing the print system can take a while: run it as a job.
	if in.Key == "printing" && in.Value == "on" {
		s.startJob(w, r, ss, "settings", "Turn on printing", hwTool, "set", in.Key, in.Value)
		return
	}
	s.audit(ss, r, "settings "+in.Key+" "+in.Value)
	if out, err := s.cmd(60*time.Second, hwTool, "set", in.Key, in.Value); err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 400, msg)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleFirmware(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "check":
		s.startJob(w, r, ss, "firmware", "Check for firmware updates", hwTool, "firmware", "check")
	case "update":
		s.startJob(w, r, ss, "firmware", "Install firmware updates", hwTool, "firmware", "update")
	default:
		fail(w, 400, "bad action")
	}
}
