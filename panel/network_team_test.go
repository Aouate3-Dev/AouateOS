package main

import "testing"

func TestParseBonding(t *testing.T) {
	txt := `Ethernet Channel Bonding Driver: v6.1

Bonding Mode: fault-tolerance (active-backup)
Currently Active Slave: eno1
MII Status: up

Slave Interface: eno1
MII Status: up
Speed: 1000 Mbps

Slave Interface: eno2
MII Status: down
Speed: Unknown
`
	mode, ports := parseBonding(txt)
	if mode != "fault-tolerance (active-backup)" || len(ports) != 2 {
		t.Fatalf("mode %q ports %v", mode, ports)
	}
	if !ports[0].Up || !ports[0].Active || ports[0].Speed != "1000 Mbps" {
		t.Errorf("eno1 wrong: %+v", ports[0])
	}
	if ports[1].Up || ports[1].Active || ports[1].Speed != "" {
		t.Errorf("eno2 wrong: %+v", ports[1])
	}
}

func TestTeamInfoOff(t *testing.T) {
	ti := teamInfo(map[string]string{"team": "no"})
	if ti["enabled"] != false {
		t.Errorf("enabled = %v", ti["enabled"])
	}
	if _, ok := ti["modes"].(map[string]string)["802.3ad"]; !ok {
		t.Error("802.3ad missing from modes")
	}
}

func TestNicNameRe(t *testing.T) {
	for _, ok := range []string{"eno1", "enp3s0f1", "eth0", "enx001122334455"} {
		if !nicNameRe.MatchString(ok) {
			t.Errorf("rejected %q", ok)
		}
	}
	for _, bad := range []string{"", "../eno1", "eno1;reboot", "eno 1", "-eno1", "averyveryverylongname"} {
		if nicNameRe.MatchString(bad) {
			t.Errorf("accepted %q", bad)
		}
	}
}
