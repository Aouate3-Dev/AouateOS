package main

// Branding: the panel shows the name, accent colors and logo of the brand chosen
// with `aouateos-brand` (a branding code at install time, or later). The brand
// files are written by root into /etc/aouateos/brand.d; the panel only reads them.

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

const brandDir = "/etc/aouateos/brand.d"

type brandInfo struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Tagline string `json:"tagline"`
	Accent  string `json:"accent"`
	Accent2 string `json:"accent2"`
	Default bool   `json:"default"`
}

var hexColor = regexp.MustCompile(`^#[0-9a-fA-F]{6}$`)
var brandID = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,31}$`)

func cleanText(s string, max int) string {
	s = strings.Map(func(r rune) rune {
		if r < 32 || r == 127 {
			return -1
		}
		return r
	}, s)
	r := []rune(strings.TrimSpace(s))
	if len(r) > max {
		r = r[:max]
	}
	return string(r)
}

// loadBrand reads brand.json; anything missing or odd falls back to the standard look.
func loadBrand(dir string) brandInfo {
	std := brandInfo{ID: "aouateos", Name: "AouateOS", Tagline: "Develop · Design · Secure · Exploit", Accent: "#3b82f6", Accent2: "#60a5fa", Default: true}
	b, err := os.ReadFile(filepath.Join(dir, "brand.json"))
	if err != nil || len(b) > 4096 {
		return std
	}
	var in brandInfo
	if json.Unmarshal(b, &in) != nil {
		return std
	}
	in.Name = cleanText(in.Name, 40)
	in.Tagline = cleanText(in.Tagline, 80)
	if in.Name == "" || !brandID.MatchString(in.ID) || !hexColor.MatchString(in.Accent) || !hexColor.MatchString(in.Accent2) {
		return std
	}
	in.Default = in.ID == "aouateos"
	return in
}

// handleBrand is public: the sign-in page needs the name and colors too.
func (s *Server) handleBrand(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-cache")
	writeJSON(w, 200, loadBrand(s.brandDir))
}

// handleBrandLogo serves the brand's logo (an SVG the installer put there).
func (s *Server) handleBrandLogo(w http.ResponseWriter, r *http.Request) {
	f, err := os.Open(filepath.Join(s.brandDir, "logo.svg"))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() || st.Size() > 256*1024 {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "image/svg+xml")
	// An SVG opened on its own must not run anything.
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; sandbox")
	w.Header().Set("Cache-Control", "no-cache")
	http.ServeContent(w, r, "logo.svg", st.ModTime(), f)
}
