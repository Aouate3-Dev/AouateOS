package main

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestStorageRegexes(t *testing.T) {
	good := []string{"/dev/sdb", "/dev/sdb1", "/dev/sdaa12", "/dev/nvme0n1", "/dev/nvme0n1p2", "/dev/md0", "/dev/mapper/crypt-media"}
	bad := []string{"", "/dev/sda;reboot", "/dev/../etc/passwd", "sdb", "/dev/loop0", "/dev/sdb1 /dev/sdc", "/dev/mapper/../x", "/etc/passwd"}
	for _, g := range good {
		if !storDevRe.MatchString(g) {
			t.Errorf("rejected %q", g)
		}
	}
	for _, b := range bad {
		if storDevRe.MatchString(b) {
			t.Errorf("accepted %q", b)
		}
	}
	for _, b := range []string{"/dev/sdb1", "/dev/md0", "/dev/mapper/x"} {
		if smartDevRe.MatchString(b) {
			t.Errorf("smart accepted %q", b)
		}
	}
	if !smartDevRe.MatchString("/dev/sda") || !smartDevRe.MatchString("/dev/nvme0n1") {
		t.Error("smart rejects a whole disk")
	}
	for _, p := range []string{"/mnt/media", "/mnt/T-Plex.1"} {
		if !mountPathRe.MatchString(p) {
			t.Errorf("rejected %q", p)
		}
	}
	for _, p := range []string{"/mnt", "/mnt/", "/mnt/a/b", "/etc", "/mnt/../etc", "/mnt/a b", "/srv/x"} {
		if mountPathRe.MatchString(p) {
			t.Errorf("accepted %q", p)
		}
	}
	if fsLabelRe.MatchString("bad label") || fsLabelRe.MatchString("waytoolonglabelx") || !fsLabelRe.MatchString("DATA-1") {
		t.Error("label check wrong")
	}
}

func TestPersistedMounts(t *testing.T) {
	f := filepath.Join(t.TempDir(), "fstab")
	os.WriteFile(f, []byte("UUID=1 / ext4 defaults 0 1\nUUID=2 /mnt/media ext4 nosuid,nofail 0 0 # aouateos-disk\n# UUID=3 /mnt/old ext4 x 0 0 # aouateos-disk\nUUID=4 /mnt/hand ext4 defaults 0 0\n"), 0o644)
	got := persistedMounts(f)
	if !reflect.DeepEqual(got, []string{"/mnt/media"}) {
		t.Errorf("got %v", got)
	}
	if len(persistedMounts(filepath.Join(t.TempDir(), "none"))) != 0 {
		t.Error("missing file should give none")
	}
}

func TestControllersFromLspci(t *testing.T) {
	out := `00:17.0 "SATA controller" "Intel Corporation" "C620 Series Chipset Family SATA Controller" -p01 "Dell" "x"
01:00.0 "Serial Attached SCSI controller" "Broadcom / LSI" "SAS3008 PCI-Express Fusion-MPT SAS-3" -r02 "LSI" "9300-8i"
02:00.0 "VGA compatible controller" "NVIDIA Corporation" "GP104GL [Quadro P4000]" -ra1 "x" "y"
03:00.0 "Non-Volatile memory controller" "Samsung" "NVMe SSD Controller" -p02 "a" "b"`
	got := controllersFromLspci(out)
	if len(got) != 3 || got[1] != "Serial Attached SCSI controller: Broadcom / LSI SAS3008 PCI-Express Fusion-MPT SAS-3" {
		t.Errorf("got %q", got)
	}
}

func TestSleepRequestChecks(t *testing.T) {
	// the same patterns the handler uses: whole SATA/SAS disks only, never NVMe or partitions
	for _, ok := range []string{"/dev/sda", "/dev/sdb", "/dev/sdaa"} {
		if !smartDevRe.MatchString(ok) {
			t.Errorf("rejected %q", ok)
		}
	}
	for _, bad := range []string{"/dev/sda1", "/dev/sda;reboot", "/dev/../sda", "sda", ""} {
		if smartDevRe.MatchString(bad) {
			t.Errorf("accepted %q", bad)
		}
	}
}
