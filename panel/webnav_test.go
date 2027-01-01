package main

import (
	"os"
	"regexp"
	"testing"
)

// Every entry in the side menu needs an icon: the menu is built in one go, so a
// missing icon stops the whole page from drawing right after sign-in.
func TestEveryMenuEntryHasAnIcon(t *testing.T) {
	b, err := os.ReadFile("web/app.js")
	if err != nil {
		t.Fatal(err)
	}
	src := string(b)
	nav := regexp.MustCompile(`(?s)const NAV = \[(.*?)\n\];`).FindStringSubmatch(src)
	icons := regexp.MustCompile(`(?s)const ICONS = \{(.*?)\n\}`).FindStringSubmatch(src)
	if nav == nil || icons == nil {
		t.Fatal("could not find NAV or ICONS in app.js")
	}
	have := map[string]bool{}
	for _, m := range regexp.MustCompile(`(?m)^\s*"?([a-z0-9]+)"?:`).FindAllStringSubmatch(icons[1], -1) {
		have[m[1]] = true
	}
	n := 0
	for _, m := range regexp.MustCompile(`\["([a-z0-9-]+)",\s*"`).FindAllStringSubmatch(nav[1], -1) {
		if m[1] == "--" {
			continue
		}
		n++
		if !have[m[1]] {
			t.Errorf("menu entry %q has no icon", m[1])
		}
	}
	if n < 20 || !have["menu"] {
		t.Errorf("parsed only %d menu entries (menu icon: %v); the test may be out of date", n, have["menu"])
	}
}
