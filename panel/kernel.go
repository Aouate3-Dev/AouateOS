package main

import (
	"net/http"
	"strings"
	"time"
)

// Kernel choice: Debian's standard kernel or the real-time one.

const kernelTool = "/usr/sbin/aouateos-kernel"

func (s *Server) handleKernel(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{}
	out, err := s.cmd(10*time.Second, kernelTool, "status")
	if err != nil {
		res["error"] = "the kernel tool isn't installed"
		writeJSON(w, 200, res)
		return
	}
	for _, l := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(strings.TrimSpace(l), "="); ok {
			res[k] = v
		}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleKernelSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Flavour string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Flavour {
	case "standard", "rt", "xanmod", "auto":
	default:
		fail(w, 400, "choose standard, rt, xanmod or auto")
		return
	}
	s.startJob(w, r, ss, "kernel", "Kernel: "+in.Flavour, kernelTool, "set", in.Flavour)
}

const perfTool = "/usr/sbin/aouateos-perf"

func (s *Server) handlePerf(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{}
	out, err := s.cmd(10*time.Second, perfTool, "status")
	if err != nil {
		res["error"] = "the performance tool isn't installed"
		writeJSON(w, 200, res)
		return
	}
	for _, l := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(strings.TrimSpace(l), "="); ok {
			res[k] = v
		}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handlePerfSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ State string }
	if !readJSON(w, r, &in) {
		return
	}
	if in.State != "on" && in.State != "off" {
		fail(w, 400, "choose on or off")
		return
	}
	s.audit(ss, r, "performance tuning "+in.State)
	if out, err := s.cmd(60*time.Second, perfTool, in.State); err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 500, msg)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}
