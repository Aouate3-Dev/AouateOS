package main

import (
	"net/http"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// System snapshots (btrfs) and rollback. /usr/sbin/aouateos-snapshot does
// the work; this file shows them and passes validated requests to it.

const snapTool = "/usr/sbin/aouateos-snapshot"

var snapIDRe = regexp.MustCompile(`^[0-9]{1,6}$`)

type snapItem struct {
	ID   string `json:"id"`
	Time int64  `json:"time"`
	Kind string `json:"kind"`
	Note string `json:"note"`
}

// parseSnapshots reads `aouateos-snapshot list` (id|time|kind|note), newest first.
func parseSnapshots(out string) []snapItem {
	items := []snapItem{}
	for _, l := range strings.Split(out, "\n") {
		f := strings.SplitN(l, "|", 4)
		if len(f) < 4 || !snapIDRe.MatchString(f[0]) {
			continue
		}
		t, _ := strconv.ParseInt(f[1], 10, 64)
		items = append(items, snapItem{ID: f[0], Time: t, Kind: f[2], Note: f[3]})
	}
	sort.Slice(items, func(i, j int) bool { return items[i].ID > items[j].ID })
	return items
}

func (s *Server) handleSnapshots(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{"enabled": false, "reason": "", "items": []snapItem{}}
	out, err := s.cmd(10*time.Second, snapTool, "status")
	if err != nil {
		res["reason"] = err.Error()
		writeJSON(w, 200, res)
		return
	}
	for _, l := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(l, "="); ok {
			switch k {
			case "enabled":
				res["enabled"] = v == "yes"
			case "reason":
				res["reason"] = v
			}
		}
	}
	if res["enabled"] == true {
		if lst, err := s.cmd(30*time.Second, snapTool, "list"); err == nil {
			res["items"] = parseSnapshots(lst)
		} else {
			res["reason"] = err.Error()
		}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleSnapshotAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, ID, Note string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "create":
		note := strings.TrimLeft(strings.TrimSpace(in.Note), "- ")
		if len(note) > 120 {
			fail(w, 400, "note is too long (120 characters at most)")
			return
		}
		args := []string{"create"}
		if note != "" {
			args = append(args, note)
		}
		s.audit(ss, r, "snapshot create")
		out, err := s.cmd(120*time.Second, snapTool, args...)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]string{"id": strings.TrimSpace(out)})
	case "delete", "rollback":
		if !snapIDRe.MatchString(in.ID) {
			fail(w, 400, "bad snapshot number")
			return
		}
		s.audit(ss, r, "snapshot "+in.Action+" "+in.ID)
		out, err := s.cmd(120*time.Second, snapTool, in.Action, in.ID)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]string{"message": strings.TrimSpace(out)})
	default:
		fail(w, 400, "unknown action")
	}
}
