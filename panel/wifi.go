package main

import (
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

const wifiTool = "/usr/sbin/aouateos-wifi"

func validSSID(s string) bool {
	if s == "" || len(s) > 32 || !utf8.ValidString(s) {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

func validWifiPass(p string) bool {
	if p == "" {
		return true // open network
	}
	if strings.ContainsAny(p, "\r\n\x00") {
		return false
	}
	if len(p) == 64 {
		for _, c := range p {
			if !strings.ContainsRune("0123456789abcdefABCDEF", c) {
				return false
			}
		}
		return true
	}
	return len(p) >= 8 && len(p) <= 63
}

func (s *Server) handleWifi(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{"available": false}
	out, err := s.cmd(10*time.Second, wifiTool, "status")
	if err != nil {
		res["error"] = err.Error()
	}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			continue
		}
		switch k {
		case "available", "manager":
			res[k] = v == "yes"
		case "device", "connected", "signal", "state":
			res[k] = v
		}
	}
	saved := []string{}
	if o, err := s.cmd(10*time.Second, wifiTool, "saved"); err == nil {
		for _, l := range strings.Split(o, "\n") {
			if l = strings.TrimSpace(l); l != "" {
				saved = append(saved, l)
			}
		}
	}
	res["saved"] = saved
	writeJSON(w, 200, res)
}

func (s *Server) handleWifiScan(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(40*time.Second, wifiTool, "scan")
	if err != nil {
		fail(w, 500, strings.TrimSpace(out+" "+err.Error()))
		return
	}
	type net struct {
		SSID     string `json:"ssid"`
		Signal   string `json:"signal"`
		Security string `json:"security"`
	}
	nets := []net{}
	for _, l := range strings.Split(out, "\n") {
		p := strings.Split(l, "\t")
		if len(p) == 3 && p[0] != "" {
			nets = append(nets, net{p[0], p[1], p[2]})
		}
	}
	writeJSON(w, 200, map[string]any{"networks": nets})
}

func (s *Server) handleWifiConnect(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ SSID, Password string }
	if !readJSON(w, r, &in) {
		return
	}
	if !validSSID(in.SSID) {
		fail(w, 400, "that network name isn't valid")
		return
	}
	if !validWifiPass(in.Password) {
		fail(w, 400, "a Wi-Fi password is 8 to 63 characters")
		return
	}
	s.audit(ss, r, "wifi connect "+in.SSID)
	out, err := s.cmdIn(70*time.Second, in.Password+"\n", wifiTool, "connect", in.SSID)
	if err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 400, msg)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleWifiForget(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ SSID string }
	if !readJSON(w, r, &in) {
		return
	}
	if !validSSID(in.SSID) {
		fail(w, 400, "that network name isn't valid")
		return
	}
	s.audit(ss, r, "wifi forget "+in.SSID)
	if out, err := s.cmd(30*time.Second, wifiTool, "forget", in.SSID); err != nil {
		fail(w, 400, strings.TrimSpace(out+" "+err.Error()))
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}
