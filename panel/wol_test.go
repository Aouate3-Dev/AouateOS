package main

import "testing"

func TestParseWOLStatus(t *testing.T) {
	out := "interface=enp0s31f6\nmac=aa:bb:cc:dd:ee:ff\nsupported=yes\nenabled=no\n" +
		"machine=Desktop|11:22:33:44:55:66\nmachine=bad name!|11:22:33:44:55:66\nmachine=NAS|nonsense\n"
	r := parseWOLStatus(out)
	if r["interface"] != "enp0s31f6" || r["supported"] != true || r["enabled"] != false {
		t.Fatalf("bad status: %v", r)
	}
	ms := r["machines"].([]wolMachine)
	if len(ms) != 1 || ms[0].Name != "Desktop" {
		t.Fatalf("only valid machines should be kept: %v", ms)
	}
}

func TestWOLValidation(t *testing.T) {
	for _, ok := range []string{"aa:bb:cc:dd:ee:ff", "AA:BB:CC:DD:EE:00"} {
		if !wolMACRe.MatchString(ok) {
			t.Errorf("%s should be valid", ok)
		}
	}
	for _, bad := range []string{"aabbccddeeff", "aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:gg", "aa:bb:cc:dd:ee:ff;rm"} {
		if wolMACRe.MatchString(bad) {
			t.Errorf("%s should be rejected", bad)
		}
	}
	for _, bad := range []string{"", "-x", "a|b", "$(id)", "a\nb"} {
		if wolNameRe.MatchString(bad) {
			t.Errorf("name %q should be rejected", bad)
		}
	}
}
