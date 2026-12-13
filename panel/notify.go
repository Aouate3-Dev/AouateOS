package main

import (
	"net/http"
	"regexp"
	"strings"
	"time"
)

const notifyTool = "/usr/sbin/aouateos-notify"

var (
	notifyKinds  = map[string]bool{"backup": true, "service": true, "disk": true, "ups": true, "system": true}
	notifyURLRe  = regexp.MustCompile(`^https?://[A-Za-z0-9._~:/?#@!$&()*+,=%-]{3,300}$`)
	notifyBadURL = "`\"'\\ "
)

func (s *Server) handleNotify(w http.ResponseWriter, r *http.Request, ss *session) {
	out, _ := s.cmd(10*time.Second, notifyTool, "--status")
	res := map[string]any{"url": "", "mute": []string{}}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			continue
		}
		switch k {
		case "url":
			res["url"] = strings.TrimSpace(v)
		case "mute":
			m := []string{}
			for _, x := range strings.Split(strings.TrimSpace(v), ",") {
				if notifyKinds[x] {
					m = append(m, x)
				}
			}
			res["mute"] = m
		}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleNotifySet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Action string
		URL    string
		Mute   []string
	}
	if !readJSON(w, r, &in) {
		return
	}
	var args []string
	switch in.Action {
	case "enable":
		args = []string{"--setup"}
		if in.URL != "" {
			if !notifyURLRe.MatchString(in.URL) || strings.ContainsAny(in.URL, notifyBadURL) || strings.HasPrefix(in.URL, "-") {
				fail(w, 400, "that isn't a valid http(s) address")
				return
			}
			args = append(args, in.URL)
		}
	case "off":
		args = []string{"--off"}
	case "test":
		args = []string{"--test"}
	case "mute":
		for _, k := range in.Mute {
			if !notifyKinds[k] {
				fail(w, 400, "unknown alert type")
				return
			}
		}
		args = []string{"--mute", strings.Join(in.Mute, ",")}
	default:
		fail(w, 400, "bad action")
		return
	}
	s.audit(ss, r, "notifications "+in.Action)
	if out, err := s.cmd(30*time.Second, notifyTool, args...); err != nil {
		fail(w, 500, strings.TrimSpace(out+" "+err.Error()))
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}
