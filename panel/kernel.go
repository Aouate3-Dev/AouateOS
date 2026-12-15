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
	case "standard", "rt", "auto":
	default:
		fail(w, 400, "choose standard, rt or auto")
		return
	}
	s.startJob(w, r, ss, "kernel", "Kernel: "+in.Flavour, kernelTool, "set", in.Flavour)
}
