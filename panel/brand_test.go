package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeBrand(t *testing.T, dir, js string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, "brand.json"), []byte(js), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestBrandDefaultsWhenMissing(t *testing.T) {
	b := loadBrand(t.TempDir())
	if b.ID != "aouateos" || b.Name != "AouateOS" || !b.Default || b.Accent != "#3b82f6" {
		t.Fatalf("%+v", b)
	}
}

func TestBrandLoadsBrenduhNet(t *testing.T) {
	d := t.TempDir()
	writeBrand(t, d, `{"id":"brenduhnet","name":"BrenduhNet OS","tagline":"Own Your Hardware","accent":"#f59e0b","accent2":"#fbbf24","bg":"#07090c","default":true}`)
	b := loadBrand(d)
	if b.ID != "brenduhnet" || b.Name != "BrenduhNet OS" || b.Accent != "#f59e0b" || b.Default {
		t.Fatalf("%+v", b) // "default" in the file is ignored: only the id decides
	}
}

func TestBrandRejectsOddValues(t *testing.T) {
	for _, js := range []string{
		`{"id":"x","name":"X","accent":"red;}</style><script>","accent2":"#112233"}`,
		`{"id":"../x","name":"X","accent":"#112233","accent2":"#112233"}`,
		`{"id":"x","name":"","accent":"#112233","accent2":"#112233"}`,
		`not json`,
	} {
		d := t.TempDir()
		writeBrand(t, d, js)
		if b := loadBrand(d); b.ID != "aouateos" {
			t.Errorf("%s accepted: %+v", js, b)
		}
	}
	d := t.TempDir()
	writeBrand(t, d, `{"id":"x","name":"A\u0007B`+strings.Repeat("c", 100)+`","accent":"#112233","accent2":"#445566"}`)
	if n := loadBrand(d).Name; len(n) > 40 || strings.ContainsRune(n, 7) {
		t.Errorf("name not cleaned: %q", n)
	}
}

func TestBrandEndpointsArePublic(t *testing.T) {
	s, _ := testServer(t)
	s.brandDir = t.TempDir()
	writeBrand(t, s.brandDir, `{"id":"brenduhnet","name":"BrenduhNet OS","tagline":"t","accent":"#f59e0b","accent2":"#fbbf24"}`)
	os.WriteFile(filepath.Join(s.brandDir, "logo.svg"), []byte(`<svg xmlns="http://www.w3.org/2000/svg"/>`), 0o644)
	h := s.routes()

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "/api/brand", nil)) // no session cookie
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "BrenduhNet OS") {
		t.Fatalf("brand: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "/brand/logo.svg", nil))
	if rec.Code != 200 || rec.Header().Get("Content-Type") != "image/svg+xml" || !strings.Contains(rec.Header().Get("Content-Security-Policy"), "sandbox") {
		t.Fatalf("logo: %d %v", rec.Code, rec.Header())
	}
	os.Remove(filepath.Join(s.brandDir, "logo.svg"))
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "/brand/logo.svg", nil))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("missing logo: %d", rec.Code)
	}
}
