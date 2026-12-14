package main

import (
	"fmt"
	"net/http"
	"os"
	"os/user"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// Computer backups: a private, per-computer backup folder on this server that a Mac
// (Time Machine) or a Windows/Linux PC (File History, any backup program over SMB)
// can use. Each one is a Samba share limited to a single user.

const (
	cbRoot   = "/srv/computer-backups"
	cbAvahi  = "/etc/avahi/services/aouateos-timemachine.service"
	cbPrefix = "Backup-"
)

var cbNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,20}$`)

type cbEntry struct {
	Name        string `json:"name"` // computer name
	Share       string `json:"share"`
	User        string `json:"user"`
	TimeMachine bool   `json:"timeMachine"`
	QuotaGB     int    `json:"quotaGB"`
	UsedBytes   int64  `json:"usedBytes"`
}

func (s *Server) cbRoot() string {
	if s.cbDir != "" {
		return s.cbDir
	}
	return cbRoot
}

func dirSize(p string) int64 {
	var n int64
	_ = filepath.WalkDir(p, func(_ string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			if i, e := d.Info(); e == nil {
				n += i.Size()
			}
		}
		return nil
	})
	return n
}

func (s *Server) cbList() []cbEntry {
	b, _ := os.ReadFile(s.cfg.SharesFile)
	out := []cbEntry{}
	for _, sh := range parseShares(string(b)) {
		if !strings.HasPrefix(sh.Name, cbPrefix) || filepath.Dir(sh.Path) != s.cbRoot() {
			continue
		}
		out = append(out, cbEntry{Name: strings.TrimPrefix(sh.Name, cbPrefix), Share: sh.Name, User: sh.Users,
			TimeMachine: sh.TimeMachine, QuotaGB: sh.QuotaGB, UsedBytes: dirSize(sh.Path)})
	}
	return out
}

func (s *Server) handleCBackups(w http.ResponseWriter, r *http.Request, ss *session) {
	users := []string{}
	if out, err := s.cmd(10*time.Second, "pdbedit", "-L"); err == nil {
		for _, l := range strings.Split(out, "\n") {
			if p := strings.Split(l, ":"); len(p) >= 2 && p[0] != "" {
				users = append(users, p[0])
			}
		}
	}
	host, _ := os.Hostname()
	writeJSON(w, 200, map[string]any{"backups": s.cbList(), "users": users, "host": host})
}

func (s *Server) handleCBackupAdd(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Name, User, Kind string
		QuotaGB          int
	}
	if !readJSON(w, r, &in) {
		return
	}
	in.Name, in.User = strings.TrimSpace(in.Name), strings.TrimSpace(in.User)
	switch {
	case !cbNameRe.MatchString(in.Name):
		fail(w, 400, "Computer name: letters, digits, - and _ (up to 21 characters)")
		return
	case !userTokenRe.MatchString(in.User) || strings.HasPrefix(in.User, "@"):
		fail(w, 400, "Choose a user")
		return
	case in.Kind != "mac" && in.Kind != "other":
		fail(w, 400, "Choose Mac or Windows/Linux")
		return
	case in.QuotaGB < 0 || in.QuotaGB > 100000:
		fail(w, 400, "Size limit must be 0 (none) to 100000 GB")
		return
	}
	if _, err := user.Lookup(in.User); err != nil && s.cbDir == "" {
		fail(w, 400, "That user doesn't exist on this server")
		return
	}
	b, _ := os.ReadFile(s.cfg.SharesFile)
	shName := cbPrefix + in.Name
	for _, e := range parseShares(string(b)) {
		if strings.EqualFold(e.Name, shName) {
			fail(w, 409, "There is already a backup for a computer with that name")
			return
		}
	}
	dir := filepath.Join(s.cbRoot(), in.Name)
	s.audit(ss, r, "computer backup add "+in.Name+" for "+in.User)
	if err := os.MkdirAll(dir, 0o770); err != nil {
		fail(w, 500, err.Error())
		return
	}
	if s.cbDir == "" { // real server: hand the folder to the user and keep others out
		if _, err := s.cmd(10*time.Second, "chown", in.User+":"+in.User, dir); err != nil {
			fail(w, 500, err.Error())
			return
		}
		_ = os.Chmod(dir, 0o700)
	}
	sh := share{Name: shName, Path: dir, Comment: "Backups for " + in.Name, Users: in.User, TimeMachine: in.Kind == "mac", QuotaGB: in.QuotaGB}
	if err := s.writeShares(strings.TrimRight(string(b), "\n") + "\n" + renderShare(sh)); err != nil {
		fail(w, 500, err.Error())
		return
	}
	s.syncAvahi()
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleCBackupRemove(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Name string
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !cbNameRe.MatchString(in.Name) {
		fail(w, 400, "bad name")
		return
	}
	b, _ := os.ReadFile(s.cfg.SharesFile)
	text, found := removeShare(string(b), cbPrefix+in.Name)
	if !found {
		fail(w, 404, "no such backup")
		return
	}
	s.audit(ss, r, "computer backup remove "+in.Name)
	// The share stops; the folder and the backups inside it are kept on purpose.
	if err := s.writeShares(text); err != nil {
		fail(w, 500, err.Error())
		return
	}
	s.syncAvahi()
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// syncAvahi advertises the Time Machine shares so Macs find them.
func (s *Server) syncAvahi() {
	path := cbAvahi
	if s.cbAvahi != "" {
		path = s.cbAvahi
	}
	var recs []string
	n := 0
	for _, e := range s.cbList() {
		if e.TimeMachine {
			recs = append(recs, fmt.Sprintf("    <txt-record>dk%d=adVN=%s,adVF=0x82</txt-record>", n, e.Share))
			n++
		}
	}
	if len(recs) == 0 {
		_ = os.Remove(path)
		return
	}
	xml := `<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">%h Time Machine</name>
  <service>
    <type>_adisk._tcp</type>
    <txt-record>sys=waMa=0,adVF=0x100</txt-record>
` + strings.Join(recs, "\n") + `
  </service>
  <service>
    <type>_smb._tcp</type>
    <port>445</port>
  </service>
</service-group>
`
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	_ = os.WriteFile(path, []byte(xml), 0o644)
}
