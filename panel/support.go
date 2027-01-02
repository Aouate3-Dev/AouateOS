package main

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// The support bundle: /usr/sbin/aouateos-support collects logs and state (secrets left out
// and scrubbed) into a .tar.gz; this streams it to the browser and deletes the copy.

const supportTool = "/usr/sbin/aouateos-support"

func (s *Server) handleSupport(w http.ResponseWriter, r *http.Request, ss *session) {
	dir, err := os.MkdirTemp("", "aouateos-support-")
	if err != nil {
		fail(w, 500, "no temporary space")
		return
	}
	defer os.RemoveAll(dir)
	s.audit(ss, r, "support bundle")
	out, err := s.cmd(180*time.Second, supportTool, "--out", dir)
	if err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 500, msg)
		return
	}
	files, _ := filepath.Glob(filepath.Join(dir, "aouateos-support-*.tar.gz"))
	if len(files) != 1 {
		fail(w, 500, "the bundle was not made")
		return
	}
	f, err := os.Open(files[0])
	if err != nil {
		fail(w, 500, "the bundle could not be read")
		return
	}
	defer f.Close()
	w.Header().Set("Content-Type", "application/gzip")
	w.Header().Set("Content-Disposition", `attachment; filename="`+filepath.Base(files[0])+`"`)
	w.Header().Set("Cache-Control", "no-store")
	_, _ = io.Copy(w, f)
}
