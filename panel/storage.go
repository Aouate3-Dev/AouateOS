package main

import (
	"encoding/json"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Disks page actions: mount, unmount, format, rescan the SAS/SATA controllers, and SMART details.
// The work is done by /usr/sbin/aouateos-disk, which repeats every check (this file is the first line).

const diskTool = "/usr/sbin/aouateos-disk"

var fstabPath = "/etc/fstab"

var (
	storDevRe   = regexp.MustCompile(`^/dev/(sd[a-z]{1,2}[0-9]{0,3}|vd[a-z]{1,2}[0-9]{0,3}|nvme[0-9]{1,2}n[0-9]{1,2}(p[0-9]{1,3})?|md[0-9]{1,3}(p[0-9]{1,3})?|mapper/[A-Za-z0-9_.-]{1,60})$`)
	smartDevRe  = regexp.MustCompile(`^/dev/(sd[a-z]{1,2}|vd[a-z]{1,2}|nvme[0-9]{1,2}n[0-9]{1,2})$`)
	mountNameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{0,30}$`)
	mountPathRe = regexp.MustCompile(`^/mnt/[A-Za-z0-9._-]{1,60}$`)
	fsLabelRe   = regexp.MustCompile(`^[A-Za-z0-9._-]{1,12}$`)
)

// persistedMounts lists the mount points this tool put in fstab (lines ending in its tag).
func persistedMounts(path string) []string {
	res := []string{}
	b, err := os.ReadFile(path)
	if err != nil {
		return res
	}
	for _, l := range strings.Split(string(b), "\n") {
		f := strings.Fields(l)
		if len(f) >= 2 && !strings.HasPrefix(f[0], "#") && strings.HasSuffix(strings.TrimSpace(l), "# aouateos-disk") {
			res = append(res, f[1])
		}
	}
	return res
}

// storageControllers names the disk controllers (SAS/RAID/SATA/NVMe) found on the PCI bus.
func (s *Server) storageControllers() []string {
	res := []string{}
	out, err := s.cmd(10*time.Second, "lspci", "-mm")
	if err != nil {
		return res
	}
	return controllersFromLspci(out)
}

func controllersFromLspci(out string) []string {
	res := []string{}
	for _, l := range strings.Split(out, "\n") {
		low := strings.ToLower(l)
		if !(strings.Contains(low, "serial attached scsi") || strings.Contains(low, "sas") || strings.Contains(low, "raid") ||
			strings.Contains(low, "sata controller") || strings.Contains(low, "ahci") || strings.Contains(low, "non-volatile memory")) {
			continue
		}
		// lspci -mm: slot "class" "vendor" "device" ...
		parts := strings.Split(l, "\"")
		if len(parts) >= 6 {
			res = append(res, strings.TrimSpace(parts[1])+": "+parts[3]+" "+parts[5])
		}
	}
	return res
}

func (s *Server) handleStorageMount(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Device, Name string
		Persist      bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !storDevRe.MatchString(in.Device) {
		fail(w, 400, "choose a partition such as /dev/sdb1")
		return
	}
	args := []string{"mount", in.Device}
	if in.Name != "" {
		if !mountNameRe.MatchString(in.Name) {
			fail(w, 400, "folder name: lowercase letters, digits, dots and dashes")
			return
		}
		args = append(args, in.Name)
	}
	if in.Persist {
		args = append(args, "--persist")
	}
	s.audit(ss, r, "disk mount "+in.Device+" "+in.Name)
	out, err := s.cmd(60*time.Second, diskTool, args...)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	writeJSON(w, 200, map[string]string{"message": strings.TrimSpace(out)})
}

func (s *Server) handleStorageUnmount(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Path   string
		Forget bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !mountPathRe.MatchString(in.Path) || strings.Contains(in.Path, "..") {
		fail(w, 400, "only drives mounted under /mnt can be unmounted here")
		return
	}
	args := []string{"unmount", in.Path}
	if in.Forget {
		args = append(args, "--forget")
	}
	s.audit(ss, r, "disk unmount "+in.Path)
	out, err := s.cmd(60*time.Second, diskTool, args...)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	writeJSON(w, 200, map[string]string{"message": strings.TrimSpace(out)})
}

// handleStorageFormat erases a disk or partition and makes a new filesystem on it. The request must
// repeat the device name, like encrypt does.
func (s *Server) handleStorageFormat(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Device, FS, Label, Confirm string
		Wipe                       bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !storDevRe.MatchString(in.Device) {
		fail(w, 400, "choose a disk or partition such as /dev/sdb")
		return
	}
	if in.FS != "ext4" && in.FS != "xfs" && in.FS != "btrfs" {
		fail(w, 400, "filesystem must be ext4, xfs or btrfs")
		return
	}
	if !fsLabelRe.MatchString(in.Label) {
		fail(w, 400, "name: up to 12 letters, digits, dots and dashes")
		return
	}
	if in.Confirm != in.Device {
		fail(w, 400, "type the device name exactly to confirm")
		return
	}
	args := []string{"format", in.Device, in.FS, in.Label}
	if in.Wipe {
		args = append(args, "--wipe")
	}
	s.audit(ss, r, "disk format "+in.Device+" "+in.FS+" "+in.Label)
	s.startJob(w, r, ss, "disk", "Format "+in.Device, diskTool, args...)
}

func (s *Server) handleStorageRescan(w http.ResponseWriter, r *http.Request, ss *session) {
	s.audit(ss, r, "disk rescan")
	out, err := s.cmd(60*time.Second, diskTool, "rescan")
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	smartMu.Lock()
	smartCache = nil // look at the new drives' health too
	smartMu.Unlock()
	writeJSON(w, 200, map[string]string{"message": strings.TrimSpace(out)})
}

// handleStorageSmart shows a drive's full SMART report. SAS drives answer in SCSI form, which smartctl
// detects by itself.
func (s *Server) handleStorageSmart(w http.ResponseWriter, r *http.Request, ss *session) {
	dev := r.URL.Query().Get("dev")
	if !smartDevRe.MatchString(dev) {
		fail(w, 400, "choose a whole disk such as /dev/sda")
		return
	}
	out, err := s.cmd(40*time.Second, "smartctl", "-x", dev)
	if out == "" && err != nil {
		fail(w, 500, err.Error())
		return
	}
	if len(out) > 60000 {
		out = out[:60000]
	}
	writeJSON(w, 200, map[string]string{"report": out})
}

// ---- drive sleep (aouateos-spindown) ----

const spindownTool = "/usr/sbin/aouateos-spindown"

// sleepStatus asks the tool about every hard drive: its setting and whether it is asleep. It never
// wakes a drive to find out.
func (s *Server) sleepStatus() map[string]json.RawMessage {
	res := map[string]json.RawMessage{}
	out, err := s.cmd(25*time.Second, spindownTool, "status", "--json")
	if err != nil {
		return res
	}
	var list []map[string]json.RawMessage
	if json.Unmarshal([]byte(out), &list) != nil {
		return res
	}
	for _, d := range list {
		var dev string
		if json.Unmarshal(d["device"], &dev) == nil && dev != "" {
			b, _ := json.Marshal(d)
			res[dev] = b
		}
	}
	return res
}

func (s *Server) handleSpindown(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Action, Device string
		Minutes        int
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !smartDevRe.MatchString(in.Device) || strings.HasPrefix(in.Device, "/dev/nvme") {
		fail(w, 400, "choose a hard drive such as /dev/sdb")
		return
	}
	var args []string
	switch in.Action {
	case "set":
		if in.Minutes < 5 || in.Minutes > 600 {
			fail(w, 400, "minutes must be between 5 and 600")
			return
		}
		args = []string{"set", in.Device, strconv.Itoa(in.Minutes)}
	case "clear", "now", "wake":
		args = []string{in.Action, in.Device}
	default:
		fail(w, 400, "action must be set, clear, now or wake")
		return
	}
	s.audit(ss, r, "drive sleep "+in.Action+" "+in.Device+" "+strconv.Itoa(in.Minutes))
	out, err := s.cmd(120*time.Second, spindownTool, args...)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	smartMu.Lock()
	smartCache = nil
	smartMu.Unlock()
	writeJSON(w, 200, map[string]string{"message": strings.TrimSpace(out)})
}
