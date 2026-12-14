package main

import (
	"net/http"
	"regexp"
	"strings"
	"time"
)

const scheduleTool = "/usr/sbin/aouateos-schedule"

var taskIDRe = regexp.MustCompile(`^[0-9a-f]{8}$`)

type schedTask struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Schedule string `json:"schedule"`
	On       bool   `json:"on"`
	Next     string `json:"next"`
	Last     string `json:"last"`
}

// parseTasks reads the task= lines printed by aouateos-schedule list.
func parseTasks(out string) []schedTask {
	ts := []schedTask{}
	for _, l := range strings.Split(out, "\n") {
		v, ok := strings.CutPrefix(l, "task=")
		if !ok {
			continue
		}
		f := strings.SplitN(v, "|", 6)
		if len(f) != 6 || !taskIDRe.MatchString(f[0]) {
			continue
		}
		ts = append(ts, schedTask{f[0], f[1], f[2], f[3] == "on", f[4], f[5]})
	}
	return ts
}

func (s *Server) handleSchedule(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(15*time.Second, scheduleTool, "list")
	if err != nil {
		writeJSON(w, 200, map[string]any{"error": err.Error(), "tasks": []schedTask{}})
		return
	}
	writeJSON(w, 200, map[string]any{"tasks": parseTasks(out)})
}

func (s *Server) handleScheduleAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Action, ID, Name, Kind, Day, Time, Command string
	}
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "add":
		sched := []string{in.Kind}
		switch in.Kind {
		case "daily":
			sched = append(sched, in.Time)
		case "weekly", "monthly":
			sched = append(sched, in.Day, in.Time)
		}
		cmd := strings.TrimSpace(in.Command)
		if cmd == "" {
			fail(w, 400, "Enter the command to run")
			return
		}
		s.audit(ss, r, "scheduled task add "+in.Name)
		args := append([]string{"add", in.Name}, sched...)
		args = append(args, "--", cmd)
		out, err := s.cmd(20*time.Second, scheduleTool, args...)
		if err != nil {
			fail(w, 400, strings.TrimSpace(err.Error()))
			return
		}
		writeJSON(w, 200, map[string]string{"id": strings.TrimSpace(out)})
	case "remove", "enable", "disable", "run":
		if !taskIDRe.MatchString(in.ID) {
			fail(w, 400, "bad task")
			return
		}
		s.audit(ss, r, "scheduled task "+in.Action+" "+in.ID)
		if _, err := s.cmd(20*time.Second, scheduleTool, in.Action, in.ID); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "logs":
		if !taskIDRe.MatchString(in.ID) {
			fail(w, 400, "bad task")
			return
		}
		out, _ := s.cmd(15*time.Second, scheduleTool, "logs", in.ID)
		writeJSON(w, 200, map[string]string{"log": out})
	default:
		fail(w, 400, "bad action")
	}
}
