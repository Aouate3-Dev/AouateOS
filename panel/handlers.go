package main

import (
	"fmt"
	"net/http"
	"os"
	"regexp"
	"sort"
	"strings"
	"time"
)

type svcDef struct{ Unit, Label string }

// Units the panel may show and control. Anything else is refused.
var services = []svcDef{
	{"ssh.service", "SSH remote login"},
	{"aouateos-firewall.service", "Firewall"},
	{"fail2ban.service", "Brute-force protection"},
	{"smbd.service", "Samba file sharing"},
	{"nfs-server.service", "NFS file sharing"},
	{"wsdd2.service", "Windows network discovery"},
	{"avahi-daemon.service", "Name discovery (mDNS)"},
	{"plexmediaserver.service", "Plex Media Server"},
	{"pihole.service", "Pi-hole DNS"},
	{"libvirtd.service", "Virtual machines (libvirt)"},
	{"xrdp.service", "Remote desktop (RDP)"},
	{"display-manager.service", "Desktop login screen"},
	{"smartmontools.service", "Disk health monitor"},
	{"homeassistant.service", "Home Assistant"},
	{"jellyfin.service", "Jellyfin"},
	{"sonarr.service", "Sonarr"},
	{"radarr.service", "Radarr"},
	{"prowlarr.service", "Prowlarr"},
	{"qbittorrent.service", "qBittorrent"},
	{"gluetun.service", "VPN client (Gluetun)"},
	{"qbittorrent-vpn.service", "qBittorrent behind the VPN"},
	{"ollama.service", "Ollama"},
	{"uptime-kuma.service", "Uptime Kuma"},
	{"syncthing.service", "Syncthing"},
	{"navidrome.service", "Navidrome"},
	{"audiobookshelf.service", "Audiobookshelf"},
	{"caddy.service", "Web names (Caddy)"},
	{"aouateos-tunnel.service", "Cloudflare Tunnel (share links)"},
	{"aouateos-panel.service", "This web panel"},
}

func unitAllowed(u string) bool {
	for _, s := range services {
		if s.Unit == u {
			return true
		}
	}
	return false
}

var nameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`)

func (s *Server) handleOverview(w http.ResponseWriter, r *http.Request, ss *session) {
	host, _ := os.Hostname()
	model, cores := cpuModel()
	mt, ma, st, sf := memInfo()
	up := strings.Fields(readTrim("/proc/uptime"))
	la := strings.Fields(readTrim("/proc/loadavg"))
	var upSec float64
	if len(up) > 0 {
		fmt.Sscanf(up[0], "%f", &upSec)
	}
	s.metrics.mu.Lock()
	hist := map[string][]float64{
		"cpu": append([]float64{}, s.metrics.cpu...), "mem": append([]float64{}, s.metrics.mem...),
		"rx": append([]float64{}, s.metrics.rx...), "tx": append([]float64{}, s.metrics.tx...),
	}
	s.metrics.mu.Unlock()
	_, rebootNeeded := os.Stat("/var/run/reboot-required")
	_, setupDone := os.Stat("/var/lib/aouateos/setup-done")
	_, fbDone := os.Stat("/var/lib/aouateos/firstboot/complete")
	writeJSON(w, 200, map[string]any{
		"host": host, "os": osPretty(), "version": s.version, "kernel": readTrim("/proc/sys/kernel/osrelease"),
		"cpuModel": model, "cores": cores, "uptime": upSec, "load": la[:min(3, len(la))],
		"memTotal": mt, "memAvail": ma, "swapTotal": st, "swapFree": sf,
		"disks": orEmpty(diskUsage()), "temps": temperatures(), "history": hist,
		"rebootNeeded": rebootNeeded == nil, "setupDone": setupDone == nil, "firstbootDone": fbDone == nil,
	})
}

// ---- storage ----

func (s *Server) handleStorage(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(10*time.Second, "lsblk", "-J", "-b", "-o", "NAME,PATH,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL,SERIAL,ROTA,TRAN,LABEL")
	res := map[string]any{}
	if err != nil {
		res["lsblkError"] = err.Error()
	} else {
		res["lsblk"] = rawJSON(out)
	}
	res["mdstat"] = readTrim("/proc/mdstat")
	res["smart"] = s.smartHealth()
	writeJSON(w, 200, res)
}

// ---- samba shares ----

func (s *Server) handleShares(w http.ResponseWriter, r *http.Request, ss *session) {
	b, _ := os.ReadFile(s.cfg.SharesFile)
	users := []map[string]string{}
	if out, err := s.cmd(10*time.Second, "pdbedit", "-L"); err == nil {
		for _, l := range strings.Split(out, "\n") {
			if p := strings.Split(l, ":"); len(p) >= 2 && p[0] != "" {
				users = append(users, map[string]string{"name": p[0]})
			}
		}
	}
	shares := parseShares(string(b))
	if shares == nil {
		shares = []share{}
	}
	writeJSON(w, 200, map[string]any{"shares": shares, "users": users})
}

func (s *Server) reloadSamba() error {
	if _, err := s.cmd(15*time.Second, "testparm", "-s"); err != nil {
		return fmt.Errorf("Samba rejected the configuration: %v", err)
	}
	_, err := s.cmd(20*time.Second, "systemctl", "reload-or-restart", "smbd.service")
	return err
}

func (s *Server) writeShares(text string) error {
	old, _ := os.ReadFile(s.cfg.SharesFile)
	if err := os.WriteFile(s.cfg.SharesFile, []byte(text), 0o644); err != nil {
		return err
	}
	if err := s.reloadSamba(); err != nil {
		_ = os.WriteFile(s.cfg.SharesFile, old, 0o644)
		return err
	}
	return nil
}

func (s *Server) handleShareAdd(w http.ResponseWriter, r *http.Request, ss *session) {
	var in share
	if !readJSON(w, r, &in) {
		return
	}
	in.Name, in.Users, in.Comment = strings.TrimSpace(in.Name), strings.TrimSpace(in.Users), strings.TrimSpace(in.Comment)
	if err := validateShare(in); err != nil {
		fail(w, 400, err.Error())
		return
	}
	b, _ := os.ReadFile(s.cfg.SharesFile)
	for _, e := range parseShares(string(b)) {
		if strings.EqualFold(e.Name, in.Name) {
			fail(w, 409, "a share with that name already exists")
			return
		}
	}
	s.audit(ss, r, "share add "+in.Name+" "+in.Path)
	if err := s.writeShares(strings.TrimRight(string(b), "\n") + "\n" + renderShare(in)); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleShareDelete(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name string }
	if !readJSON(w, r, &in) {
		return
	}
	if !shareNameRe.MatchString(in.Name) {
		fail(w, 400, "bad share name")
		return
	}
	b, _ := os.ReadFile(s.cfg.SharesFile)
	text, found := removeShare(string(b), in.Name)
	if !found {
		fail(w, 404, "no such share")
		return
	}
	s.audit(ss, r, "share delete "+in.Name)
	if err := s.writeShares(text); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleSambaUser(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ User, Password string }
	if !readJSON(w, r, &in) {
		return
	}
	if !userRe.MatchString(in.User) {
		fail(w, 400, "bad user name")
		return
	}
	if len(in.Password) < 8 || len(in.Password) > 128 || strings.ContainsAny(in.Password, "\r\n\x00") {
		fail(w, 400, "password must be 8 to 128 characters")
		return
	}
	if _, err := s.cmd(5*time.Second, "id", "-u", in.User); err != nil {
		fail(w, 400, "there is no system user with that name; create it first (adduser "+in.User+")")
		return
	}
	s.audit(ss, r, "samba user set "+in.User)
	if _, err := s.cmdIn(15*time.Second, in.Password+"\n"+in.Password+"\n", "smbpasswd", "-s", "-a", in.User); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleSambaUserDelete(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ User string }
	if !readJSON(w, r, &in) {
		return
	}
	if !userRe.MatchString(in.User) {
		fail(w, 400, "bad user name")
		return
	}
	s.audit(ss, r, "samba user remove "+in.User)
	if _, err := s.cmd(15*time.Second, "smbpasswd", "-x", in.User); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- services ----

type svcState struct {
	Unit    string `json:"unit"`
	Label   string `json:"label"`
	Active  string `json:"active"`
	Sub     string `json:"sub"`
	Enabled string `json:"enabled"`
}

func (s *Server) serviceStates() []svcState {
	args := []string{"show", "-p", "Id,LoadState,ActiveState,SubState,UnitFileState", "--"}
	for _, d := range services {
		args = append(args, d.Unit)
	}
	out, _ := s.cmd(10*time.Second, "systemctl", args...)
	labels := map[string]string{}
	for _, d := range services {
		labels[d.Unit] = d.Label
	}
	var res []svcState
	for _, block := range strings.Split(out, "\n\n") {
		kv := map[string]string{}
		for _, l := range strings.Split(block, "\n") {
			if k, v, ok := strings.Cut(l, "="); ok {
				kv[k] = v
			}
		}
		id := kv["Id"]
		if id == "" || kv["LoadState"] == "not-found" || labels[id] == "" {
			continue
		}
		res = append(res, svcState{Unit: id, Label: labels[id], Active: kv["ActiveState"], Sub: kv["SubState"], Enabled: kv["UnitFileState"]})
	}
	return res
}

func (s *Server) handleServices(w http.ResponseWriter, r *http.Request, ss *session) {
	res := s.serviceStates()
	if res == nil {
		res = []svcState{}
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleServiceAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Unit, Action string }
	if !readJSON(w, r, &in) {
		return
	}
	if !unitAllowed(in.Unit) {
		fail(w, 400, "that service can't be managed here")
		return
	}
	switch in.Action {
	case "start", "stop", "restart", "enable", "disable":
	default:
		fail(w, 400, "bad action")
		return
	}
	// Never cut off the way back in.
	if (in.Action == "stop" || in.Action == "disable") &&
		(in.Unit == "aouateos-panel.service" || in.Unit == "aouateos-firewall.service") {
		fail(w, 400, "stopping that from the panel would lock you out; use the console if you really need to")
		return
	}
	s.audit(ss, r, "service "+in.Action+" "+in.Unit)
	args := []string{in.Action, "--", in.Unit}
	if in.Action == "enable" || in.Action == "disable" {
		args = []string{in.Action, "--now", "--", in.Unit}
	}
	if in.Unit == "aouateos-panel.service" && in.Action == "restart" {
		go func() { time.Sleep(time.Second); s.cmd(20*time.Second, "systemctl", args...) }()
		writeJSON(w, 200, map[string]bool{"ok": true})
		return
	}
	if _, err := s.cmd(60*time.Second, "systemctl", args...); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- firewall ----

func (s *Server) handleFirewall(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(10*time.Second, "/usr/sbin/aouateos-firewall", "list")
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	var res []map[string]any
	for _, l := range strings.Split(out, "\n") {
		f := strings.Fields(l)
		if len(f) < 2 {
			continue
		}
		res = append(res, map[string]any{"name": f[0], "on": f[1] == "on", "desc": strings.TrimSpace(strings.Join(f[2:], " "))})
	}
	if res == nil {
		res = []map[string]any{}
	}
	writeJSON(w, 200, res)
}

var presetRe = regexp.MustCompile(`^[a-z0-9-]+$`)

func (s *Server) handleFirewallSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Preset string
		On     bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !presetRe.MatchString(in.Preset) {
		fail(w, 400, "bad preset")
		return
	}
	if !in.On && (in.Preset == "panel") {
		fail(w, 400, "turning that off would lock you out of this panel; use the console")
		return
	}
	verb := "disable"
	if in.On {
		verb = "enable"
	}
	s.audit(ss, r, "firewall "+verb+" "+in.Preset)
	if _, err := s.cmd(30*time.Second, "/usr/sbin/aouateos-firewall", verb, in.Preset); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- virtual machines ----

func (s *Server) handleVMs(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(15*time.Second, "virsh", "-c", "qemu:///system", "list", "--all")
	if err != nil {
		writeJSON(w, 200, map[string]any{"vms": []any{}, "error": err.Error()})
		return
	}
	vms := []map[string]any{}
	for _, l := range strings.Split(out, "\n") {
		f := strings.Fields(l)
		if len(f) < 3 || f[0] == "Id" || strings.HasPrefix(f[0], "---") {
			continue
		}
		vm := map[string]any{"name": f[1], "state": strings.Join(f[2:], " ")}
		if info, err := s.cmd(10*time.Second, "virsh", "-c", "qemu:///system", "dominfo", f[1]); err == nil {
			for _, il := range strings.Split(info, "\n") {
				if k, v, ok := strings.Cut(il, ":"); ok {
					switch strings.TrimSpace(k) {
					case "CPU(s)":
						vm["cpus"] = strings.TrimSpace(v)
					case "Max memory":
						vm["memory"] = strings.TrimSpace(v)
					case "Autostart":
						vm["autostart"] = strings.TrimSpace(v) == "enable"
					}
				}
			}
		}
		vms = append(vms, vm)
	}
	writeJSON(w, 200, map[string]any{"vms": vms})
}

func (s *Server) handleVMAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name, Action string }
	if !readJSON(w, r, &in) {
		return
	}
	if !nameRe.MatchString(in.Name) {
		fail(w, 400, "bad VM name")
		return
	}
	var args []string
	switch in.Action {
	case "eject":
		// Take the install disc out (sdc is where the panel puts it).
		s.audit(ss, r, "vm eject "+in.Name)
		_, errCfg := s.cmd(30*time.Second, "virsh", "-c", "qemu:///system", "change-media", in.Name, "sdc", "--eject", "--config")
		_, _ = s.cmd(30*time.Second, "virsh", "-c", "qemu:///system", "change-media", in.Name, "sdc", "--eject", "--live")
		if errCfg != nil {
			fail(w, 500, "there's no install disc to remove")
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
		return
	case "start", "shutdown", "reboot", "destroy", "suspend", "resume":
		args = []string{in.Action, in.Name}
	case "autostart":
		args = []string{"autostart", in.Name}
	case "noautostart":
		args = []string{"autostart", "--disable", in.Name}
	default:
		fail(w, 400, "bad action")
		return
	}
	s.audit(ss, r, "vm "+in.Action+" "+in.Name)
	if _, err := s.cmd(30*time.Second, "virsh", append([]string{"-c", "qemu:///system"}, args...)...); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- containers ----

func (s *Server) handleContainers(w http.ResponseWriter, r *http.Request, ss *session) {
	if name := r.URL.Query().Get("logs"); name != "" {
		if !nameRe.MatchString(name) {
			fail(w, 400, "bad name")
			return
		}
		out, err := s.cmd(15*time.Second, "podman", "logs", "--tail", "300", name)
		if err != nil && out == "" {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]string{"logs": out})
		return
	}
	out, err := s.cmd(15*time.Second, "podman", "ps", "-a", "--format", "json")
	if err != nil {
		writeJSON(w, 200, map[string]any{"containers": []any{}, "error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]any{"containers": rawJSON(out)})
}

func (s *Server) handleContainerAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name, Action string }
	if !readJSON(w, r, &in) {
		return
	}
	if !nameRe.MatchString(in.Name) {
		fail(w, 400, "bad container name")
		return
	}
	switch in.Action {
	case "start", "stop", "restart":
	default:
		fail(w, 400, "bad action")
		return
	}
	s.audit(ss, r, "container "+in.Action+" "+in.Name)
	if _, err := s.cmd(90*time.Second, "podman", in.Action, in.Name); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- app catalog ----

func (s *Server) handleApps(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(15*time.Second, "/usr/sbin/aouateos-app", "list")
	if err != nil {
		writeJSON(w, 200, map[string]any{"text": "", "error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"text": out})
}

func (s *Server) handleAppAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ App, Action string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.App {
	case "homeassistant", "jellyfin", "arr", "ollama", "vpn-torrent", "uptime-kuma", "syncthing", "navidrome", "audiobookshelf":
	default:
		fail(w, 400, "unknown app")
		return
	}
	switch in.Action {
	case "install", "remove":
		s.startJob(w, r, ss, "app", strings.Title(in.Action)+" "+in.App, "/usr/sbin/aouateos-app", in.Action, in.App)
	default:
		fail(w, 400, "bad action")
	}
}

// ---- software toolkits ----

var toolIDs = map[string]bool{
	"pentest": true, "netmon": true, "hardening": true, "devtools": true, "embedded": true,
	"adminutils": true, "vscode": true, "android-studio": true, "makers": true,
	"fabrication": true, "repair": true, "kicad-3d": true, "printserver": true, "wireless": true, "webtest": true,
	"recon": true, "exploit": true, "forensics": true,
}

func (s *Server) handleTools(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(15*time.Second, "/usr/sbin/aouateos-tools", "list")
	if err != nil {
		writeJSON(w, 200, map[string]any{"tools": []any{}, "error": err.Error()})
		return
	}
	list := []map[string]any{}
	for _, l := range strings.Split(strings.TrimSpace(out), "\n") {
		f := strings.SplitN(l, "|", 4)
		if len(f) != 4 {
			continue
		}
		list = append(list, map[string]any{"id": f[0], "installed": f[1] == "installed", "desktop": f[2] == "1", "desc": f[3]})
	}
	writeJSON(w, 200, map[string]any{"tools": list})
}

func (s *Server) handleToolInstall(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Tool string }
	if !readJSON(w, r, &in) {
		return
	}
	if !toolIDs[in.Tool] {
		fail(w, 400, "unknown toolkit")
		return
	}
	s.startJob(w, r, ss, "tool", "Install "+in.Tool, "/usr/sbin/aouateos-tools", "install", in.Tool)
}

// ---- game streaming status ----

func (s *Server) handleStreaming(w http.ResponseWriter, r *http.Request, ss *session) {
	res := map[string]any{}
	gpus := []string{}
	if out, err := s.cmd(10*time.Second, "lspci", "-mm"); err == nil {
		for _, l := range strings.Split(out, "\n") {
			if strings.Contains(l, "VGA") || strings.Contains(l, "3D controller") || strings.Contains(l, "Display controller") {
				gpus = append(gpus, strings.ReplaceAll(l, `"`, ""))
			}
		}
	}
	res["gpus"] = gpus
	if out, err := s.cmd(10*time.Second, "nvidia-smi", "--query-gpu=name,driver_version,encoder.stats.sessionCount", "--format=csv,noheader"); err == nil {
		res["nvidia"] = strings.TrimSpace(out)
	}
	enc := []string{}
	if out, err := s.cmd(10*time.Second, "vainfo", "--display", "drm", "--device", "/dev/dri/renderD128"); err == nil {
		for _, l := range strings.Split(out, "\n") {
			if strings.Contains(l, "EncSlice") || strings.Contains(l, "EncPicture") {
				enc = append(enc, strings.TrimSpace(l))
			}
		}
	}
	res["vaapiEncoders"] = enc
	run := func(name string) bool {
		_, err := s.cmd(5*time.Second, "pgrep", "-x", name)
		return err == nil
	}
	res["steamRunning"] = run("steam")
	res["sunshineRunning"] = run("sunshine")
	_, e1 := os.Stat("/etc/X11/xorg.conf.d/20-aouateos-headless.conf")
	_, e2 := os.Stat("/etc/default/grub.d/91-aouateos-headless.cfg")
	res["virtualMonitor"] = e1 == nil || e2 == nil
	if b, err := os.ReadFile("/proc/sys/vm/max_map_count"); err == nil {
		res["maxMapCount"] = strings.TrimSpace(string(b))
	}
	res["gamemode"] = fileExists("/usr/bin/gamemoded")
	res["gamescope"] = fileExists("/usr/games/gamescope") || fileExists("/usr/bin/gamescope")
	res["firewallSteam"] = fileExists("/etc/aouateos/firewall.d/steam.nft")
	res["firewallSunshine"] = fileExists("/etc/aouateos/firewall.d/sunshine.nft")
	writeJSON(w, 200, res)
}

func fileExists(p string) bool { _, err := os.Stat(p); return err == nil }

// ---- updates ----

func (s *Server) handleUpdates(w http.ResponseWriter, r *http.Request, ss *session) {
	out, _ := s.cmd(60*time.Second, "apt", "list", "--upgradable")
	pk := []map[string]string{}
	for _, l := range strings.Split(out, "\n") {
		if !strings.Contains(l, "upgradable from") {
			continue
		}
		f := strings.Fields(l)
		if len(f) < 2 {
			continue
		}
		name, _, _ := strings.Cut(f[0], "/")
		old := ""
		if i := strings.Index(l, "upgradable from: "); i >= 0 {
			old = strings.TrimSuffix(l[i+len("upgradable from: "):], "]")
		}
		pk = append(pk, map[string]string{"name": name, "new": f[1], "old": old})
	}
	sort.Slice(pk, func(i, j int) bool { return pk[i]["name"] < pk[j]["name"] })
	var last string
	if fi, err := os.Stat("/var/lib/apt/periodic/update-success-stamp"); err == nil {
		last = fi.ModTime().Format(time.RFC3339)
	}
	_, reboot := os.Stat("/var/run/reboot-required")
	writeJSON(w, 200, map[string]any{"packages": pk, "lastCheck": last, "rebootNeeded": reboot == nil})
}

func (s *Server) handleUpdatesAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "check":
		s.startJob(w, r, ss, "apt", "Check for updates", "apt-get", "update")
	case "apply":
		s.startJob(w, r, ss, "apt", "Install updates", "apt-get", "-y", "-o", "Dpkg::Options::=--force-confold", "dist-upgrade")
	default:
		fail(w, 400, "bad action")
	}
}

// ---- backups ----

func (s *Server) handleBackup(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(30*time.Second, "/usr/sbin/aouateos-backup", "status")
	res := map[string]string{"status": out}
	if err != nil {
		res["error"] = err.Error()
	}
	if r.URL.Query().Get("list") != "" {
		l, _ := s.cmd(60*time.Second, "/usr/sbin/aouateos-backup", "list")
		res["list"] = l
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleBackupAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Action, Target string
		Creds          map[string]string
	}
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "setup":
		if !backupTargetRe.MatchString(in.Target) || !validBackupTarget(in.Target) {
			fail(w, 400, "that backup target isn't valid. Use /mnt/drive, user@host:/path, sftp:user@host:/path, b2:bucket:path or s3:endpoint/bucket/path")
			return
		}
		var lines []string
		for k, v := range in.Creds {
			if !backupCredKeys[k] || !backupCredRe.MatchString(v) {
				fail(w, 400, "bad cloud key: "+k)
				return
			}
			lines = append(lines, k+"="+v)
		}
		s.audit(ss, r, "backup setup "+in.Target)
		if len(lines) > 0 {
			sort.Strings(lines)
			if _, err := s.cmdIn(20*time.Second, strings.Join(lines, "\n")+"\n", "/usr/sbin/aouateos-backup", "credentials"); err != nil {
				fail(w, 500, err.Error())
				return
			}
		}
		s.startJob(w, r, ss, "backup", "Set up backups", "/usr/sbin/aouateos-backup", "setup", in.Target)
	case "password":
		out, err := s.cmd(10*time.Second, "/usr/sbin/aouateos-backup", "show-password")
		if err != nil {
			fail(w, 404, "no encrypted cloud backup is set up")
			return
		}
		s.audit(ss, r, "backup password shown")
		writeJSON(w, 200, map[string]string{"password": strings.TrimSpace(out)})
	case "run":
		s.startJob(w, r, ss, "backup", "Back up now", "/usr/sbin/aouateos-backup", "run")
	case "check":
		s.startJob(w, r, ss, "backup", "Verify backups", "/usr/sbin/aouateos-backup", "check")
	default:
		fail(w, 400, "bad action")
	}
}

// ---- logs and power ----

func (s *Server) handleLogs(w http.ResponseWriter, r *http.Request, ss *session) {
	unit := r.URL.Query().Get("unit")
	lines := 200
	if n := r.URL.Query().Get("lines"); n != "" {
		fmt.Sscanf(n, "%d", &lines)
	}
	lines = max(20, min(lines, 2000))
	args := []string{"--no-pager", "-o", "short-iso", "-n", fmt.Sprint(lines)}
	switch {
	case unit == "kernel":
		args = append(args, "-k")
	case unit == "aouateos-firstboot" || unit == "aouateos-backup" || unit == "aouateos-panel":
		args = append(args, "-u", unit)
	case unitAllowed(unit):
		args = append(args, "-u", unit)
	default:
		fail(w, 400, "unknown log")
		return
	}
	out, err := s.cmd(20*time.Second, "journalctl", args...)
	if err != nil && out == "" {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]string{"log": out})
}

func (s *Server) handlePower(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action string }
	if !readJSON(w, r, &in) {
		return
	}
	var verb string
	switch in.Action {
	case "reboot":
		verb = "reboot"
	case "shutdown":
		verb = "poweroff"
	default:
		fail(w, 400, "bad action")
		return
	}
	s.audit(ss, r, "power "+verb)
	go func() { time.Sleep(2 * time.Second); s.cmd(30*time.Second, "systemctl", verb) }()
	writeJSON(w, 200, map[string]bool{"ok": true})
}

var (
	vpnUserRe   = regexp.MustCompile(`^[A-Za-z0-9@._+-]{1,128}$`)
	vpnRemoteRe = regexp.MustCompile(`(?mi)^[ \t]*remote[ \t]+\S+`)
	vpnForbidRe = regexp.MustCompile(`(?mi)^[ \t]*(up|down|route-up|route-pre-down|ipchange|tls-verify|auth-user-pass-verify|client-connect|client-disconnect|learn-address|plugin|script-security|setenv|setenv-safe|management)([ \t]|$)`)
)

// checkOVPN accepts a plain OpenVPN client profile without script hooks.
func checkOVPN(text string) error {
	switch {
	case len(text) == 0 || len(text) > 262144:
		return fmt.Errorf("the profile is empty or too large")
	case strings.ContainsRune(text, 0):
		return fmt.Errorf("that isn't a text file")
	case !vpnRemoteRe.MatchString(text):
		return fmt.Errorf("that doesn't look like an OpenVPN profile (no remote line)")
	case vpnForbidRe.MatchString(text):
		return fmt.Errorf("profiles with script or plugin directives aren't allowed")
	}
	return nil
}

// handleVPNConfig stores the OpenVPN profile and login for the VPN torrent app.
func (s *Server) handleVPNConfig(w http.ResponseWriter, r *http.Request, ss *session) {
	r.Body = http.MaxBytesReader(w, r.Body, 400<<10)
	var in struct{ Ovpn, User, Password string }
	if !readJSON(w, r, &in) {
		return
	}
	if err := checkOVPN(in.Ovpn); err != nil {
		fail(w, 400, err.Error())
		return
	}
	if !vpnUserRe.MatchString(in.User) {
		fail(w, 400, "the VPN username has characters that aren't allowed")
		return
	}
	if len(in.Password) == 0 || len(in.Password) > 200 || strings.ContainsAny(in.Password, "\r\n\"\\") || strings.ContainsFunc(in.Password, func(r rune) bool { return r < 0x20 || r == 0x7f }) {
		fail(w, 400, "the VPN password has characters that aren't allowed (quotes, backslashes, line breaks)")
		return
	}
	f, err := os.CreateTemp("", "aouateos-ovpn-*")
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	defer os.Remove(f.Name())
	if err := f.Chmod(0o600); err != nil {
		fail(w, 500, err.Error())
		return
	}
	_, werr := f.WriteString(in.Ovpn)
	f.Close()
	if werr != nil {
		fail(w, 500, werr.Error())
		return
	}
	s.audit(ss, r, "vpn profile saved")
	if _, err := s.cmdIn(30*time.Second, in.User+"\n"+in.Password+"\n", "/usr/sbin/aouateos-app", "vpn-config", f.Name()); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

var (
	backupTargetRe = regexp.MustCompile(`^[A-Za-z0-9@:/._~+=,-]{1,300}$`)
	backupCredRe   = regexp.MustCompile(`^[A-Za-z0-9/+=._@:-]{1,200}$`)
	backupCredKeys = map[string]bool{"B2_ACCOUNT_ID": true, "B2_ACCOUNT_KEY": true, "AWS_ACCESS_KEY_ID": true, "AWS_SECRET_ACCESS_KEY": true,
		"AWS_DEFAULT_REGION": true, "AZURE_ACCOUNT_NAME": true, "AZURE_ACCOUNT_KEY": true}
)

// validBackupTarget mirrors what aouateos-backup setup accepts.
func validBackupTarget(t string) bool {
	if strings.HasPrefix(t, "-") || strings.Contains(t, "..") {
		return false
	}
	for _, p := range []string{"s3:", "b2:", "sftp:"} {
		if strings.HasPrefix(t, p) {
			return len(t) > len(p)
		}
	}
	if strings.HasPrefix(t, "/") {
		return true
	}
	at, colon := strings.Index(t, "@"), strings.Index(t, ":")
	return at > 0 && colon > at+1 && colon+1 < len(t) && t[colon+1] == '/'
}

var diskDevRe = regexp.MustCompile(`^/dev/(sd[a-z]{1,2}|vd[a-z]{1,2}|nvme[0-9]{1,2}n[0-9]{1,2})$`)
var diskNameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,20}$`)

// handleDiskEncrypt formats a spare disk with LUKS and mounts it under /srv.
// It erases the disk, so the request must repeat the device name.
func (s *Server) handleDiskEncrypt(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Device, Name, Confirm string
		Wipe                  bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !diskDevRe.MatchString(in.Device) {
		fail(w, 400, "choose a whole disk such as /dev/sdb")
		return
	}
	if !diskNameRe.MatchString(in.Name) {
		fail(w, 400, "name: lowercase letters, digits and dashes")
		return
	}
	if in.Confirm != in.Device {
		fail(w, 400, "type the device name exactly to confirm")
		return
	}
	args := []string{"encrypt", in.Device, in.Name}
	if in.Wipe {
		args = append(args, "--wipe")
	}
	s.audit(ss, r, "disk encrypt "+in.Device+" as "+in.Name)
	s.startJob(w, r, ss, "disk", "Encrypt "+in.Device, "/usr/sbin/aouateos-disk", args...)
}
