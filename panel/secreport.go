package main

import (
	"encoding/json"
	"net/http"
	"time"
)

const secreportTool = "/usr/sbin/aouateos-secreport"

// GET returns the last security report (Lynis + debsecan); POST starts a new one as a job.
func (s *Server) handleSecReport(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(10*time.Second, secreportTool, "show")
	var rep map[string]any
	if err != nil || json.Unmarshal([]byte(out), &rep) != nil {
		rep = map[string]any{"none": true}
	}
	writeJSON(w, 200, rep)
}

func (s *Server) handleSecReportRun(w http.ResponseWriter, r *http.Request, ss *session) {
	s.startJob(w, r, ss, "secreport", "Security report", secreportTool, "run")
}
