package main

import (
	"net/http"
	"regexp"
	"strings"
	"time"
)

const wolTool = "/usr/sbin/aouateos-wol"

var (
	wolMACRe  = regexp.MustCompile(`^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$`)
	wolNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}$`)
)

type wolMachine struct {
	Name string `json:"name"`
	MAC  string `json:"mac"`
}

// parseWOLStatus reads the key=value lines printed by aouateos-wol status.
func parseWOLStatus(out string) map[string]any {
	res := map[string]any{"interface": "", "mac": "", "supported": false, "enabled": false, "machines": []wolMachine{}}
	machines := []wolMachine{}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			continue
		}
		switch k {
		case "interface", "mac":
			res[k] = v
		case "supported", "enabled":
			res[k] = v == "yes"
		case "machine":
			if n, m, ok := strings.Cut(v, "|"); ok && wolNameRe.MatchString(n) && wolMACRe.MatchString(m) {
				machines = append(machines, wolMachine{n, m})
			}
		}
	}
	res["machines"] = machines
	return res
}

func (s *Server) handleWOL(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(10*time.Second, wolTool, "status")
	if err != nil {
		writeJSON(w, 200, map[string]any{"error": err.Error(), "machines": []wolMachine{}})
		return
	}
	writeJSON(w, 200, parseWOLStatus(out))
}

func (s *Server) handleWOLAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, Name, MAC string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "enable", "disable":
		s.audit(ss, r, "wake-on-lan "+in.Action)
		if out, err := s.cmd(20*time.Second, wolTool, in.Action); err != nil {
			fail(w, 500, strings.TrimSpace(out+" "+err.Error()))
			return
		}
	case "add":
		if !wolNameRe.MatchString(in.Name) || !wolMACRe.MatchString(in.MAC) {
			fail(w, 400, "Give it a name and a MAC address like aa:bb:cc:dd:ee:ff")
			return
		}
		s.audit(ss, r, "wake-on-lan add "+in.Name)
		if _, err := s.cmd(10*time.Second, wolTool, "add", in.Name, in.MAC); err != nil {
			fail(w, 500, err.Error())
			return
		}
	case "remove":
		if !wolNameRe.MatchString(in.Name) {
			fail(w, 400, "bad name")
			return
		}
		s.audit(ss, r, "wake-on-lan remove "+in.Name)
		if _, err := s.cmd(10*time.Second, wolTool, "remove", in.Name); err != nil {
			fail(w, 500, err.Error())
			return
		}
	case "wake":
		target := in.Name
		if target == "" {
			target = in.MAC
		}
		if !wolNameRe.MatchString(target) && !wolMACRe.MatchString(target) {
			fail(w, 400, "bad machine")
			return
		}
		s.audit(ss, r, "wake-on-lan wake "+target)
		if _, err := s.cmd(10*time.Second, wolTool, "wake", target); err != nil {
			fail(w, 500, err.Error())
			return
		}
	default:
		fail(w, 400, "bad action")
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}
