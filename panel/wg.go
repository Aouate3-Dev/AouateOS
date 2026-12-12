package main

import (
	"net/http"
	"regexp"
	"strings"
	"time"
)

const wgTool = "/usr/sbin/aouateos-wg"

var (
	wgNameRe     = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,30}$`)
	wgEndpointRe = regexp.MustCompile(`^[A-Za-z0-9.-]{1,253}$`)
)

type wgPeer struct {
	Name      string `json:"name"`
	Address   string `json:"address"`
	Handshake string `json:"handshake"`
}

func parseWGPeers(out string) []wgPeer {
	ps := []wgPeer{}
	for _, l := range strings.Split(out, "\n") {
		f := strings.SplitN(l, "|", 3)
		if len(f) == 3 && wgNameRe.MatchString(f[0]) {
			ps = append(ps, wgPeer{Name: f[0], Address: f[1], Handshake: f[2]})
		}
	}
	return ps
}

func (s *Server) handleWG(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{"installed": false, "configured": false, "active": "", "endpoint": "", "port": "51820", "peers": []wgPeer{}}
	out, err := s.cmd(10*time.Second, wgTool, "status")
	if err != nil {
		res["error"] = err.Error()
		writeJSON(w, 200, res)
		return
	}
	for _, l := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(l, "="); ok {
			switch k {
			case "installed", "configured":
				res[k] = v == "yes"
			case "active", "endpoint", "port":
				res[k] = v
			}
		}
	}
	if res["configured"] == true {
		if lst, err := s.cmd(10*time.Second, wgTool, "list"); err == nil {
			res["peers"] = parseWGPeers(lst)
		}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleWGAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, Name, Endpoint string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "init":
		if !wgEndpointRe.MatchString(in.Endpoint) || strings.HasPrefix(in.Endpoint, "-") || strings.HasPrefix(in.Endpoint, ".") {
			fail(w, 400, "enter your public address or dynamic-DNS name, like home.example.com")
			return
		}
		s.audit(ss, r, "wireguard init")
		s.startJob(w, r, ss, "wg", "Set up remote access", wgTool, "init", in.Endpoint)
	case "off":
		s.audit(ss, r, "wireguard off")
		if _, err := s.cmd(60*time.Second, wgTool, "off"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "add", "remove", "show":
		if !wgNameRe.MatchString(in.Name) {
			fail(w, 400, "device name: lowercase letters, digits and dashes")
			return
		}
		if in.Action == "show" {
			out, err := s.cmd(20*time.Second, wgTool, "show", in.Name)
			if err != nil {
				fail(w, 404, "no such device")
				return
			}
			s.audit(ss, r, "wireguard show "+in.Name)
			qr, _ := s.cmdIn(20*time.Second, out, "qrencode", "-t", "SVG", "-o", "-", "-m", "2")
			writeJSON(w, 200, map[string]string{"config": out, "qr": qr})
			return
		}
		s.audit(ss, r, "wireguard "+in.Action+" "+in.Name)
		if _, err := s.cmd(60*time.Second, wgTool, in.Action, in.Name); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	default:
		fail(w, 400, "bad action")
	}
}
