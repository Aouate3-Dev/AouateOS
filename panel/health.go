package main

import (
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type healthItem struct {
	Level string `json:"level"` // ok, warn, bad
	Text  string `json:"text"`
	Link  string `json:"link,omitempty"`
}

type checkItem struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Blurb    string `json:"blurb"`
	Done     bool   `json:"done"`
	Optional bool   `json:"optional"`
	Link     string `json:"link,omitempty"`
}

func backupConfigured() bool {
	b, err := os.ReadFile("/etc/aouateos/backup.conf")
	if err != nil {
		return false
	}
	return targetSetRe.Match(b)
}

var targetSetRe = regexp.MustCompile(`(?m)^TARGET="?[^"\s]`)

// backupAge parses /var/lib/aouateos/backup-last ("OK <iso>" or "FAILED <iso> msg").
func parseBackupLast(s string, now time.Time) (ok bool, age time.Duration, known bool) {
	f := strings.Fields(strings.TrimSpace(s))
	if len(f) < 2 {
		return false, 0, false
	}
	t, err := time.Parse(time.RFC3339, f[1])
	if err != nil {
		return false, 0, false
	}
	return f[0] == "OK", now.Sub(t), true
}

func humanAge(d time.Duration) string {
	switch {
	case d < 2*time.Hour:
		return fmt.Sprintf("%d minutes", int(d.Minutes()))
	case d < 48*time.Hour:
		return fmt.Sprintf("%d hours", int(d.Hours()))
	}
	return fmt.Sprintf("%d days", int(d.Hours()/24))
}

func (s *Server) healthItems(now time.Time) []healthItem {
	var out []healthItem
	if fileExists("/var/run/reboot-required") {
		out = append(out, healthItem{"warn", "A restart is needed to finish installing updates.", "updates"})
	}
	for _, sv := range s.serviceStates() {
		if sv.Active == "failed" {
			out = append(out, healthItem{"bad", sv.Label + " has failed.", "services"})
		}
	}
	for _, d := range diskUsage() {
		switch {
		case d.Pct >= 95:
			out = append(out, healthItem{"bad", fmt.Sprintf("%s is %.0f%% full.", d.Mount, d.Pct), "storage"})
		case d.Pct >= 85:
			out = append(out, healthItem{"warn", fmt.Sprintf("%s is %.0f%% full.", d.Mount, d.Pct), "storage"})
		}
	}
	if backupConfigured() {
		ok, age, known := parseBackupLast(readTrim("/var/lib/aouateos/backup-last"), now)
		switch {
		case !known:
			out = append(out, healthItem{"warn", "Backups are set up but haven't run yet.", "backups"})
		case !ok:
			out = append(out, healthItem{"bad", "The last backup failed.", "backups"})
		case age > 72*time.Hour:
			out = append(out, healthItem{"warn", "The last backup was " + humanAge(age) + " ago.", "backups"})
		}
	}
	for _, t := range temperatures() {
		if t.C >= 85 {
			out = append(out, healthItem{"warn", fmt.Sprintf("%s is hot (%.0f °C).", t.Label, t.C), ""})
		}
	}
	if matches, _ := filepath.Glob("/sys/class/power_supply/BAT*"); len(matches) > 0 {
		cap, _ := strconv.Atoi(readTrim(matches[0] + "/capacity"))
		if st := readTrim(matches[0] + "/status"); st == "Discharging" && cap > 0 && cap <= 20 {
			out = append(out, healthItem{"warn", fmt.Sprintf("Running on battery (%d%% left).", cap), "settings"})
		}
	}
	if out == nil {
		out = []healthItem{}
	}
	return out
}

func (s *Server) checklist(user string) []checkItem {
	host, _ := os.Hostname()
	apps, _ := filepath.Glob("/etc/containers/systemd/*.container")
	notify := false
	if b, err := os.ReadFile("/etc/aouateos/notify.conf"); err == nil {
		notify = strings.Contains(string(b), "\nNTFY_URL=http") || strings.HasPrefix(string(b), "NTFY_URL=http")
	}
	return []checkItem{
		{"setup", "Finish the setup wizard", "Name, network, file sharing and the rest, in one guided pass. Run sudo aouateos-setup on the server.", fileExists("/var/lib/aouateos/setup-done"), false, ""},
		{"name", "Give this server a name", "A short name your devices can find it by.", host != "aouateos" && host != "debian" && host != "localhost", false, ""},
		{"2fa", "Turn on two-factor sign-in", "A code from your phone on top of your password.", s.totp.enabled(user), false, "security"},
		{"backup", "Set up backups", "A daily copy of your files to a drive or the cloud.", backupConfigured(), false, "backups"},
		{"alerts", "Get alerts on your phone", "Failed backups, dead disks and stopped services, sent to you.", notify, false, "notifications"},
		{"tunnel", "Share files outside your network", "Download links that expire, through a Cloudflare Tunnel.", fileExists("/etc/aouateos/cloudflared.env"), true, "links"},
		{"remote", "Reach this server from anywhere", "A private VPN to your phone or laptop.", fileExists("/etc/wireguard/wg0.conf") || fileExists("/var/lib/tailscale/tailscaled.state"), true, "remote"},
		{"apps", "Install an app", "Jellyfin, Home Assistant, Syncthing and more, in one click.", len(apps) > 0, true, "apps"},
	}
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request, ss *session) {
	writeJSON(w, 200, map[string]any{"items": s.healthItems(time.Now()), "checklist": s.checklist(ss.User)})
}
