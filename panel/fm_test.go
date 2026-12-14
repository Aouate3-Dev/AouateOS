package main

import (
	"bytes"
	"encoding/json"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func fmFixture(t *testing.T) (h http.Handler, c *http.Cookie, hdr map[string]string, root, outside string) {
	t.Helper()
	s, root := linkFixture(t)
	outside = t.TempDir()
	_ = os.WriteFile(filepath.Join(outside, "victim.txt"), []byte("KEEP"), 0o644)
	_ = os.Symlink(outside, filepath.Join(root, "docs", "link-out"))
	h = s.routes()
	c, tok := login(t, h)
	hdr = map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	return
}

func fmPost(h http.Handler, c *http.Cookie, hdr map[string]string, body map[string]any) *httptest.ResponseRecorder {
	b, _ := json.Marshal(body)
	return do(h, "POST", "/api/fm/op", string(b), hdr, c)
}

func TestFMListAndDownload(t *testing.T) {
	h, c, _, _, _ := fmFixture(t)
	w := do(h, "GET", "/api/fm", "", nil, c)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"share:Files"`) {
		t.Fatalf("roots: %d %s", w.Code, w.Body)
	}
	w = do(h, "GET", "/api/fm?root="+url.QueryEscape("share:Files")+"&path=docs", "", nil, c)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"a.txt"`) || !strings.Contains(w.Body.String(), `"link":true`) {
		t.Fatalf("list: %d %s", w.Code, w.Body)
	}
	w = do(h, "GET", "/api/fm/download?root="+url.QueryEscape("share:Files")+"&path=docs/a.txt", "", nil, c)
	if w.Code != 200 || w.Body.String() != "hello" || !strings.Contains(w.Header().Get("Content-Disposition"), "attachment") {
		t.Fatalf("download: %d %q %v", w.Code, w.Body, w.Header())
	}
	if w.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Error("download must not be sniffed")
	}
	// Symlinks that leave the share can't be listed or downloaded.
	for _, p := range []string{"docs/escape.txt", "outside", "../../etc/passwd", "docs/link-out/victim.txt"} {
		if w := do(h, "GET", "/api/fm/download?root="+url.QueryEscape("share:Files")+"&path="+url.QueryEscape(p), "", nil, c); w.Code == 200 {
			t.Errorf("download %q should be refused", p)
		}
	}
	if w := do(h, "GET", "/api/fm?root="+url.QueryEscape("share:Files")+"&path=outside", "", nil, c); w.Code == 200 {
		t.Error("listing through an outside symlink should be refused")
	}
	if w := do(h, "GET", "/api/fm?root=nope", "", nil, c); w.Code != 400 {
		t.Errorf("unknown root: %d", w.Code)
	}
	if w := do(h, "GET", "/api/fm", "", nil, nil); w.Code != 401 {
		t.Errorf("signed out: %d", w.Code)
	}
}

func TestFMOps(t *testing.T) {
	h, c, hdr, root, outside := fmFixture(t)
	R := "share:Files"
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "mkdir", "name": "new"}); w.Code != 200 {
		t.Fatalf("mkdir: %d %s", w.Code, w.Body)
	}
	if st, err := os.Stat(filepath.Join(root, "docs", "new")); err != nil || !st.IsDir() {
		t.Fatal("folder wasn't created")
	}
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "mkdir", "name": "new"}); w.Code == 200 {
		t.Error("mkdir over an existing name should fail")
	}
	for _, bad := range []string{"", ".", "..", "a/b", "../x", ".aouateos-upload-1"} {
		if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "mkdir", "name": bad}); w.Code != 400 {
			t.Errorf("name %q should be refused, got %d", bad, w.Code)
		}
	}
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "rename", "name": "a.txt", "to": "z.txt"}); w.Code != 200 {
		t.Fatalf("rename: %d %s", w.Code, w.Body)
	}
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "rename", "name": "z.txt", "to": "new"}); w.Code != 409 {
		t.Errorf("rename onto an existing name: %d", w.Code)
	}
	// Deleting a symlink removes the link, never what it points at.
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "delete", "name": "link-out"}); w.Code != 200 {
		t.Fatalf("delete symlink: %d %s", w.Code, w.Body)
	}
	if _, err := os.Stat(filepath.Join(outside, "victim.txt")); err != nil {
		t.Fatal("deleting a symlink removed the file outside the share!")
	}
	// A non-empty folder needs recursive; a recursive delete must not follow links inside it.
	_ = os.Symlink(outside, filepath.Join(root, "docs", "sub", "link2"))
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "delete", "name": "sub"}); w.Code != 409 {
		t.Errorf("non-empty folder without recursive: %d", w.Code)
	}
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "docs", "action": "delete", "name": "sub", "recursive": true}); w.Code != 200 {
		t.Fatalf("recursive delete: %d %s", w.Code, w.Body)
	}
	if _, err := os.Stat(filepath.Join(outside, "victim.txt")); err != nil {
		t.Fatal("recursive delete followed a symlink out of the share!")
	}
	// Paths that climb out are refused.
	if w := fmPost(h, c, hdr, map[string]any{"root": R, "path": "../..", "action": "mkdir", "name": "x"}); w.Code == 200 {
		if _, err := os.Stat(filepath.Join(filepath.Dir(root), "x")); err == nil {
			t.Fatal("created a folder outside the share")
		}
	}
	// CSRF and sign-in are required.
	if w := do(h, "POST", "/api/fm/op", `{"root":"share:Files","action":"mkdir","name":"q"}`, map[string]string{"Origin": "https://panel.test"}, c); w.Code != 403 {
		t.Errorf("missing CSRF token: %d", w.Code)
	}
}

func upload(h http.Handler, c *http.Cookie, hdr map[string]string, query, name, content string) *httptest.ResponseRecorder {
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	fw, _ := mw.CreateFormFile("file", name)
	_, _ = fw.Write([]byte(content))
	_ = mw.Close()
	req := httptest.NewRequest("POST", "/api/fm/upload?"+query, &buf)
	req.Host = "panel.test"
	req.RemoteAddr = "192.168.1.10:5555"
	req.Header.Set("Content-Type", mw.FormDataContentType())
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	req.AddCookie(c)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	return w
}

func TestFMUpload(t *testing.T) {
	h, c, hdr, root, outside := fmFixture(t)
	q := "root=" + url.QueryEscape("share:Files") + "&path=docs"
	if w := upload(h, c, hdr, q, "up.txt", "payload"); w.Code != 200 {
		t.Fatalf("upload: %d %s", w.Code, w.Body)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "docs", "up.txt")); string(b) != "payload" {
		t.Fatalf("uploaded content: %q", b)
	}
	// No overwrite, and no writing through a symlink.
	if w := upload(h, c, hdr, q, "up.txt", "second"); w.Code == 200 {
		t.Error("uploading over an existing file should fail")
	}
	if w := upload(h, c, hdr, q, "escape.txt", "evil"); w.Code == 200 {
		t.Error("uploading onto a symlink name should fail")
	}
	if b, _ := os.ReadFile(filepath.Join(outside, "victim.txt")); string(b) != "KEEP" {
		t.Fatal("upload altered a file outside the share")
	}
	// Names with path parts are reduced to the base name inside the folder.
	if w := upload(h, c, hdr, q, "../../evil.txt", "x"); w.Code != 200 {
		t.Fatalf("traversal name: %d %s", w.Code, w.Body)
	}
	if _, err := os.Stat(filepath.Join(root, "docs", "evil.txt")); err != nil {
		t.Error("expected the file under its base name in the chosen folder")
	}
	if _, err := os.Stat(filepath.Join(root, "evil.txt")); err == nil {
		t.Error("file escaped the chosen folder")
	}
	// No leftovers from the temporary names.
	ents, _ := os.ReadDir(filepath.Join(root, "docs"))
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".aouateos-upload-") {
			t.Errorf("temporary file left behind: %s", e.Name())
		}
	}
	// A request without a token is refused before anything is written.
	if w := upload(h, c, map[string]string{"Origin": "https://panel.test"}, q, "no.txt", "x"); w.Code != 403 {
		t.Errorf("upload without CSRF token: %d", w.Code)
	}
}
