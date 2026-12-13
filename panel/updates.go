package main

import (
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

const updateTool = "/usr/sbin/aouateos-update"

// updateValues lists what each automatic-update setting accepts; the tool
// checks again (and validates the restart time itself).
var updateValues = map[string][]string{
	"mode":   {"security", "all", "off"},
	"reboot": {"on", "off"},
}

type updatePkg struct {
	Name     string `json:"name"`
	New      string `json:"new"`
	Old      string `json:"old"`
	Security bool   `json:"security"`
}

// parseUpgradable reads `apt list --upgradable`. A package counts as a
// security update when it comes from a "-security" suite.
func parseUpgradable(out string) []updatePkg {
	pk := []updatePkg{}
	for _, l := range strings.Split(out, "\n") {
		if !strings.Contains(l, "upgradable from") {
			continue
		}
		f := strings.Fields(l)
		if len(f) < 2 {
			continue
		}
		name, suites, _ := strings.Cut(f[0], "/")
		old := ""
		if i := strings.Index(l, "upgradable from: "); i >= 0 {
			old = strings.TrimSuffix(l[i+len("upgradable from: "):], "]")
		}
		pk = append(pk, updatePkg{Name: name, New: f[1], Old: old, Security: strings.Contains(suites, "-security")})
	}
	sort.Slice(pk, func(i, j int) bool { return pk[i].Name < pk[j].Name })
	return pk
}

func (s *Server) handleUpdates(w http.ResponseWriter, r *http.Request, ss *session) {
	out, _ := s.cmd(60*time.Second, "apt", "list", "--upgradable")
	pk := parseUpgradable(out)
	nsec := 0
	for _, p := range pk {
		if p.Security {
			nsec++
		}
	}
	var last string
	if fi, err := os.Stat("/var/lib/apt/periodic/update-success-stamp"); err == nil {
		last = fi.ModTime().Format(time.RFC3339)
	}
	_, reboot := os.Stat("/var/run/reboot-required")
	auto := map[string]string{"mode": "security", "reboot": "off", "reboottime": "04:00"}
	if st, err := s.cmd(10*time.Second, updateTool, "status"); err == nil {
		for _, l := range strings.Split(st, "\n") {
			if k, v, ok := strings.Cut(l, "="); ok {
				if _, known := auto[k]; known {
					auto[k] = strings.TrimSpace(v)
				}
			}
		}
	}
	// The newest restore point, so the page can say what an update can be
	// rolled back to.
	snap := map[string]any{"enabled": false}
	if st, err := s.cmd(10*time.Second, snapTool, "status"); err == nil && strings.Contains(st, "enabled=yes") {
		snap["enabled"] = true
		if lst, err := s.cmd(30*time.Second, snapTool, "list"); err == nil {
			if items := parseSnapshots(lst); len(items) > 0 {
				snap["last"] = items[0]
			}
		}
	}
	writeJSON(w, 200, map[string]any{
		"packages": pk, "security": nsec, "lastCheck": last, "rebootNeeded": reboot == nil,
		"auto": auto, "snapshots": snap,
	})
}

func (s *Server) handleUpdatesAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, Key, Value string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "check":
		s.startJob(w, r, ss, "apt", "Check for updates", "apt-get", "update")
	case "apply":
		// The apt hook takes a restore point before packages change.
		s.startJob(w, r, ss, "apt", "Install updates", "apt-get", "-y", "-o", "Dpkg::Options::=--force-confold", "dist-upgrade")
	case "apps":
		s.startJob(w, r, ss, "apt", "Update apps", updateTool, "apps")
	case "set":
		ok := false
		for _, v := range updateValues[in.Key] {
			ok = ok || v == in.Value
		}
		if in.Key == "reboottime" && len(in.Value) == 5 {
			ok = true // the tool checks the HH:MM form
		}
		if !ok {
			fail(w, 400, "unknown setting or value")
			return
		}
		s.audit(ss, r, "updates "+in.Key+" "+in.Value)
		if out, err := s.cmd(30*time.Second, updateTool, "set", in.Key, in.Value); err != nil {
			msg := strings.TrimSpace(out)
			if msg == "" {
				msg = err.Error()
			}
			fail(w, 400, msg)
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	default:
		fail(w, 400, "bad action")
	}
}
