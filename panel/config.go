package main

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Saving and restoring this server's settings. /usr/sbin/aouateos-config
// encrypts and unpacks the file; this file passes it a validated passphrase
// on stdin (never on a command line) and moves the file in and out.

const configTool = "/usr/sbin/aouateos-config"
const maxConfigUpload = 32 << 20

// validConfigPass: long enough to mean something, one line, no control chars.
func validConfigPass(p string) bool {
	if len(p) < 8 || len(p) > 200 {
		return false
	}
	for _, c := range p {
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

func (s *Server) handleConfigExport(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Passphrase string }
	if !readJSON(w, r, &in) {
		return
	}
	if !validConfigPass(in.Passphrase) {
		fail(w, 400, "the passphrase must be 8 to 200 characters on one line")
		return
	}
	dir, err := os.MkdirTemp("", "aouateos-config-")
	if err != nil {
		fail(w, 500, "no temporary space")
		return
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "export.enc")
	s.audit(ss, r, "settings export")
	if out, err := s.cmdIn(120*time.Second, in.Passphrase+"\n", configTool, "export", path); err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 500, msg)
		return
	}
	f, err := os.Open(path)
	if err != nil {
		fail(w, 500, "the export produced no file")
		return
	}
	defer f.Close()
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Disposition", `attachment; filename="aouateos-settings-`+time.Now().Format("2006-01-02")+`.aoc"`)
	w.Header().Set("Cache-Control", "no-store")
	_, _ = io.Copy(w, f)
}

func (s *Server) handleConfigImport(w http.ResponseWriter, r *http.Request, ss *session) {
	r.Body = http.MaxBytesReader(w, r.Body, maxConfigUpload)
	if err := r.ParseMultipartForm(1 << 20); err != nil {
		fail(w, 400, "couldn't read the upload (is the file under 32 MB?)")
		return
	}
	pass := r.FormValue("passphrase")
	if !validConfigPass(pass) {
		fail(w, 400, "enter the passphrase you chose when you saved the file")
		return
	}
	up, _, err := r.FormFile("file")
	if err != nil {
		fail(w, 400, "choose the settings file")
		return
	}
	defer up.Close()
	dir, err := os.MkdirTemp("", "aouateos-config-")
	if err != nil {
		fail(w, 500, "no temporary space")
		return
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "import.enc")
	dst, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		fail(w, 500, "no temporary space")
		return
	}
	_, cerr := io.Copy(dst, up)
	dst.Close()
	if cerr != nil {
		fail(w, 400, "the upload was cut off")
		return
	}
	s.audit(ss, r, "settings import")
	out, err := s.cmdIn(180*time.Second, pass+"\n", configTool, "import", path)
	msg := strings.TrimSpace(out)
	if err != nil {
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 400, msg)
		return
	}
	writeJSON(w, 200, map[string]string{"message": msg})
}
