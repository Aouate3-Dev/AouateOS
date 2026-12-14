package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

type share struct {
	Name     string `json:"name"`
	Path     string `json:"path"`
	Comment  string `json:"comment"`
	Users    string `json:"users"`
	ReadOnly bool   `json:"readonly"`
	// TimeMachine marks a share Macs can use for Time Machine; QuotaGB caps its size (0 = none).
	TimeMachine bool `json:"timeMachine,omitempty"`
	QuotaGB     int  `json:"quotaGB,omitempty"`
}

var (
	shareNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9 _.-]{0,30}$`)
	userTokenRe = regexp.MustCompile(`^@?[a-z_][a-z0-9_.-]{0,31}$`)
	reserved    = map[string]bool{"global": true, "homes": true, "printers": true, "print$": true, "ipc$": true}
	shareRoots  = []string{"/srv", "/mnt", "/media", "/home", "/data"}
)

// parseShares reads the [section] blocks of aouateos-shares.conf.
func parseShares(text string) []share {
	var out []share
	var cur *share
	for _, line := range strings.Split(text, "\n") {
		t := strings.TrimSpace(line)
		if strings.HasPrefix(t, "[") && strings.HasSuffix(t, "]") {
			out = append(out, share{Name: t[1 : len(t)-1]})
			cur = &out[len(out)-1]
			continue
		}
		if cur == nil || t == "" || strings.HasPrefix(t, "#") || strings.HasPrefix(t, ";") {
			continue
		}
		k, v, ok := strings.Cut(t, "=")
		if !ok {
			continue
		}
		k, v = strings.ToLower(strings.TrimSpace(k)), strings.TrimSpace(v)
		switch k {
		case "path":
			cur.Path = v
		case "comment":
			cur.Comment = v
		case "valid users":
			cur.Users = v
		case "fruit:time_machine":
			cur.TimeMachine = strings.EqualFold(v, "yes")
		case "fruit:time_machine_max_size":
			if n, err := strconv.Atoi(strings.TrimSuffix(strings.ToUpper(v), "G")); err == nil {
				cur.QuotaGB = n
			}
		case "read only":
			cur.ReadOnly = strings.EqualFold(v, "yes") || strings.EqualFold(v, "true")
		case "writable", "writeable":
			cur.ReadOnly = !(strings.EqualFold(v, "yes") || strings.EqualFold(v, "true"))
		}
	}
	return out
}

func validateShare(sh share) error {
	if !shareNameRe.MatchString(sh.Name) || reserved[strings.ToLower(sh.Name)] {
		return fmt.Errorf("share name: letters, digits, space, . _ - (max 31)")
	}
	p := filepath.Clean(sh.Path)
	if !filepath.IsAbs(p) {
		return fmt.Errorf("path must be absolute")
	}
	ok := false
	for _, r := range shareRoots {
		if p == r || strings.HasPrefix(p, r+"/") {
			ok = true
		}
	}
	if !ok {
		return fmt.Errorf("path must be under %s", strings.Join(shareRoots, ", "))
	}
	if fi, err := os.Stat(p); err != nil || !fi.IsDir() {
		return fmt.Errorf("%s is not an existing folder", p)
	}
	if len(sh.Comment) > 80 || strings.ContainsAny(sh.Comment, "\r\n\x00") {
		return fmt.Errorf("description too long")
	}
	if sh.Users != "" {
		for _, u := range strings.Fields(sh.Users) {
			if !userTokenRe.MatchString(u) {
				return fmt.Errorf("allowed users: space-separated user names or @groups")
			}
		}
	}
	return nil
}

func renderShare(sh share) string {
	var b strings.Builder
	fmt.Fprintf(&b, "\n[%s]\n", sh.Name)
	if sh.Comment != "" {
		fmt.Fprintf(&b, "   comment = %s\n", sh.Comment)
	}
	fmt.Fprintf(&b, "   path = %s\n", filepath.Clean(sh.Path))
	if sh.Users != "" {
		fmt.Fprintf(&b, "   valid users = %s\n", sh.Users)
	}
	ro := "no"
	if sh.ReadOnly {
		ro = "yes"
	}
	fmt.Fprintf(&b, "   read only = %s\n   create mask = 0664\n   directory mask = 2775\n", ro)
	if sh.TimeMachine {
		b.WriteString("   fruit:time_machine = yes\n   durable handles = yes\n   kernel oplocks = no\n   kernel share modes = no\n   posix locking = no\n")
		if sh.QuotaGB > 0 {
			fmt.Fprintf(&b, "   fruit:time_machine_max_size = %dG\n", sh.QuotaGB)
		}
	}
	return b.String()
}

// removeShare drops one [section] and keeps everything else as written.
func removeShare(text, name string) (string, bool) {
	lines := strings.Split(text, "\n")
	var out []string
	skip, found := false, false
	for _, l := range lines {
		t := strings.TrimSpace(l)
		if strings.HasPrefix(t, "[") && strings.HasSuffix(t, "]") {
			skip = strings.EqualFold(t[1:len(t)-1], name)
			if skip {
				found = true
			}
		}
		if !skip {
			out = append(out, l)
		}
	}
	return strings.TrimRight(strings.Join(out, "\n"), "\n") + "\n", found
}
