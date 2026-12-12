package main

import (
	"archive/zip"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"io/fs"
	"log"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

// Share links: a signed-in admin picks a file or folder inside a Samba share
// and gets a link that outsiders can open without an account. The public side
// is a separate, tiny HTTP server on localhost (a Cloudflare Tunnel connects to
// it), which only knows /s/<token>. It can never reach the admin panel.

const (
	linksFile    = "/var/lib/aouateos/links.json"
	publicURLCfg = "/etc/aouateos/public-url"
	tunnelTool   = "/usr/sbin/aouateos-tunnel"
	pbkdfIter    = 210000
)

type link struct {
	ID       string `json:"id"` // the secret token in the URL
	Share    string `json:"share"`
	Root     string `json:"root"` // resolved folder of the Samba share when the link was made
	Rel      string `json:"rel"`  // path inside it ("" = the whole share)
	Name     string `json:"name"`
	Dir      bool   `json:"dir"`
	Created  int64  `json:"created"`
	Expires  int64  `json:"expires"`
	Salt     string `json:"salt,omitempty"`
	Hash     string `json:"hash,omitempty"`
	MaxDL    int    `json:"maxDownloads"` // 0 = unlimited
	Count    int    `json:"count"`
	CreatedB string `json:"createdBy"`
}

func (l *link) hasPassword() bool { return l.Hash != "" }

func (l *link) usable(now time.Time) bool {
	return now.Unix() < l.Expires && (l.MaxDL == 0 || l.Count < l.MaxDL)
}

type linkStore struct {
	mu    sync.Mutex
	path  string
	links map[string]*link
}

func newLinkStore(path string) *linkStore {
	ls := &linkStore{path: path, links: map[string]*link{}}
	if b, err := os.ReadFile(path); err == nil {
		var list []*link
		if json.Unmarshal(b, &list) == nil {
			for _, l := range list {
				ls.links[l.ID] = l
			}
		}
	}
	return ls
}

// saveLocked writes atomically with root-only permissions. Caller holds mu.
func (ls *linkStore) saveLocked() error {
	list := make([]*link, 0, len(ls.links))
	for _, l := range ls.links {
		list = append(list, l)
	}
	b, err := json.Marshal(list)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(ls.path), 0o700); err != nil {
		return err
	}
	tmp := ls.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, ls.path)
}

func (ls *linkStore) add(l *link) error {
	ls.mu.Lock()
	defer ls.mu.Unlock()
	ls.links[l.ID] = l
	if err := ls.saveLocked(); err != nil {
		delete(ls.links, l.ID)
		return err
	}
	return nil
}

func (ls *linkStore) remove(id string) bool {
	ls.mu.Lock()
	defer ls.mu.Unlock()
	if _, ok := ls.links[id]; !ok {
		return false
	}
	delete(ls.links, id)
	_ = ls.saveLocked()
	return true
}

func (ls *linkStore) get(id string) (link, bool) {
	ls.mu.Lock()
	defer ls.mu.Unlock()
	l, ok := ls.links[id]
	if !ok {
		return link{}, false
	}
	return *l, true
}

// take counts one download if the link is still usable; false means it isn't.
func (ls *linkStore) take(id string, now time.Time) bool {
	ls.mu.Lock()
	defer ls.mu.Unlock()
	l, ok := ls.links[id]
	if !ok || !l.usable(now) {
		return false
	}
	l.Count++
	_ = ls.saveLocked()
	return true
}

func (ls *linkStore) list() []link {
	ls.mu.Lock()
	defer ls.mu.Unlock()
	out := make([]link, 0, len(ls.links))
	for _, l := range ls.links {
		out = append(out, *l)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Created > out[j].Created })
	return out
}

// purge drops links that expired more than a day ago.
func (ls *linkStore) purge(now time.Time) {
	ls.mu.Lock()
	defer ls.mu.Unlock()
	changed := false
	for id, l := range ls.links {
		if now.Unix() > l.Expires+86400 {
			delete(ls.links, id)
			changed = true
		}
	}
	if changed {
		_ = ls.saveLocked()
	}
}

func newToken() (string, error) {
	b := make([]byte, 24) // 192 bits
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

var tokenRe = regexp.MustCompile(`^[A-Za-z0-9_-]{32}$`)

func hashPassword(pw string, salt []byte) (string, error) {
	k, err := pbkdf2.Key(sha256.New, pw, salt, pbkdfIter, 32)
	if err != nil {
		return "", err
	}
	return base64.RawStdEncoding.EncodeToString(k), nil
}

func (l *link) checkPassword(pw string) bool {
	if !l.hasPassword() {
		return true
	}
	salt, err := base64.RawStdEncoding.DecodeString(l.Salt)
	if err != nil {
		return false
	}
	h, err := hashPassword(pw, salt)
	if err != nil {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(h), []byte(l.Hash)) == 1
}

// ---- safe paths ----

// resolveIn joins rel onto root and makes sure the real location (after
// following symlinks) is still inside root.
func resolveIn(root, rel string) (string, error) {
	if strings.ContainsRune(rel, 0) {
		return "", errors.New("bad path")
	}
	realRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return "", errors.New("that folder isn't available")
	}
	target := filepath.Join(realRoot, filepath.FromSlash(filepath.Clean("/"+rel)))
	real, err := filepath.EvalSymlinks(target)
	if err != nil {
		return "", errors.New("no such file or folder")
	}
	if real != realRoot && !strings.HasPrefix(real, realRoot+string(filepath.Separator)) {
		return "", errors.New("that path leaves the shared folder")
	}
	return real, nil
}

func cleanRel(rel string) string {
	c := filepath.ToSlash(filepath.Clean("/" + rel))
	return strings.TrimPrefix(c, "/")
}

// shareRoot finds the folder of a Samba share by name.
func (s *Server) shareRoot(name string) (string, bool) {
	b, _ := os.ReadFile(s.cfg.SharesFile)
	for _, sh := range parseShares(string(b)) {
		if sh.Name == name {
			return sh.Path, true
		}
	}
	return "", false
}

// ---- admin API ----

type fileEntry struct {
	Name string `json:"name"`
	Dir  bool   `json:"dir"`
	Size int64  `json:"size"`
	Time int64  `json:"time"`
}

func (s *Server) handleFiles(w http.ResponseWriter, r *http.Request, ss *session) {
	name := r.URL.Query().Get("share")
	if name == "" {
		b, _ := os.ReadFile(s.cfg.SharesFile)
		shares := []string{}
		for _, sh := range parseShares(string(b)) {
			shares = append(shares, sh.Name)
		}
		writeJSON(w, 200, map[string]any{"shares": shares})
		return
	}
	root, ok := s.shareRoot(name)
	if !ok {
		fail(w, 404, "no such share")
		return
	}
	rel := cleanRel(r.URL.Query().Get("path"))
	dir, err := resolveIn(root, rel)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		fail(w, 400, "can't open that folder")
		return
	}
	list := []fileEntry{}
	for _, e := range ents {
		if e.Type()&fs.ModeSymlink != 0 {
			continue // links inside shares are not offered
		}
		info, err := e.Info()
		if err != nil || !(e.IsDir() || info.Mode().IsRegular()) {
			continue
		}
		list = append(list, fileEntry{Name: e.Name(), Dir: e.IsDir(), Size: info.Size(), Time: info.ModTime().Unix()})
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].Dir != list[j].Dir {
			return list[i].Dir
		}
		return strings.ToLower(list[i].Name) < strings.ToLower(list[j].Name)
	})
	writeJSON(w, 200, map[string]any{"share": name, "path": rel, "entries": list})
}

func (s *Server) publicBase() string {
	b, _ := os.ReadFile(publicURLCfg)
	return strings.TrimRight(strings.TrimSpace(string(b)), "/")
}

type linkView struct {
	ID       string `json:"id"`
	URL      string `json:"url"`
	Share    string `json:"share"`
	Path     string `json:"path"`
	Name     string `json:"name"`
	Dir      bool   `json:"dir"`
	Created  int64  `json:"created"`
	Expires  int64  `json:"expires"`
	Password bool   `json:"password"`
	MaxDL    int    `json:"maxDownloads"`
	Count    int    `json:"count"`
	Active   bool   `json:"active"`
}

func (s *Server) view(l link) linkView {
	u := ""
	if b := s.publicBase(); b != "" {
		u = b + "/s/" + l.ID
	}
	return linkView{ID: l.ID, URL: u, Share: l.Share, Path: l.Rel, Name: l.Name, Dir: l.Dir, Created: l.Created, Expires: l.Expires,
		Password: l.hasPassword(), MaxDL: l.MaxDL, Count: l.Count, Active: l.usable(time.Now())}
}

func (s *Server) handleLinks(w http.ResponseWriter, r *http.Request, ss *session) {
	views := []linkView{}
	for _, l := range s.links.list() {
		views = append(views, s.view(l))
	}
	res := map[string]any{"links": views, "publicURL": s.publicBase(), "tunnel": map[string]any{}}
	if out, err := s.cmd(10*time.Second, tunnelTool, "status"); err == nil {
		t := map[string]any{}
		for _, l := range strings.Split(out, "\n") {
			if k, v, ok := strings.Cut(l, "="); ok {
				t[k] = v
			}
		}
		res["tunnel"] = t
	}
	writeJSON(w, 200, res)
}

func (s *Server) handleLinkCreate(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Share, Path, Password string
		Hours, MaxDownloads   int
	}
	if !readJSON(w, r, &in) {
		return
	}
	if in.Hours < 1 || in.Hours > 24*365 {
		fail(w, 400, "expiry must be between 1 hour and 1 year")
		return
	}
	if in.MaxDownloads < 0 || in.MaxDownloads > 100000 {
		fail(w, 400, "download limit must be between 0 (no limit) and 100000")
		return
	}
	if in.Password != "" && (len(in.Password) < 8 || len(in.Password) > 200) {
		fail(w, 400, "password must be 8 to 200 characters")
		return
	}
	if s.publicBase() == "" {
		fail(w, 409, "set up public access first (Share links page)")
		return
	}
	root, ok := s.shareRoot(in.Share)
	if !ok {
		fail(w, 404, "no such share")
		return
	}
	rel := cleanRel(in.Path)
	real, err := resolveIn(root, rel)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	st, err := os.Lstat(real)
	if err != nil || !(st.IsDir() || st.Mode().IsRegular()) {
		fail(w, 400, "only files and folders can be shared")
		return
	}
	realRoot, _ := filepath.EvalSymlinks(root)
	tok, err := newToken()
	if err != nil {
		fail(w, 500, "no randomness available")
		return
	}
	name := filepath.Base(real)
	if rel == "" {
		name = in.Share
	}
	l := &link{ID: tok, Share: in.Share, Root: realRoot, Rel: rel, Name: name, Dir: st.IsDir(),
		Created: time.Now().Unix(), Expires: time.Now().Add(time.Duration(in.Hours) * time.Hour).Unix(), MaxDL: in.MaxDownloads, CreatedB: ss.User}
	if in.Password != "" {
		salt := make([]byte, 16)
		_, _ = rand.Read(salt)
		h, err := hashPassword(in.Password, salt)
		if err != nil {
			fail(w, 500, "couldn't protect the link")
			return
		}
		l.Salt, l.Hash = base64.RawStdEncoding.EncodeToString(salt), h
	}
	s.audit(ss, r, fmt.Sprintf("link create share=%s path=%q", in.Share, rel))
	if err := s.links.add(l); err != nil {
		fail(w, 500, "couldn't save the link")
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true, "link": s.view(*l)})
}

func (s *Server) handleLinkDelete(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ ID string }
	if !readJSON(w, r, &in) {
		return
	}
	if !tokenRe.MatchString(in.ID) || !s.links.remove(in.ID) {
		fail(w, 404, "no such link")
		return
	}
	s.audit(ss, r, "link revoke")
	writeJSON(w, 200, map[string]bool{"ok": true})
}

var tunnelTokenRe = regexp.MustCompile(`^[A-Za-z0-9+/=_-]{40,1000}$`)

// handlePublicSetup saves the public address and connects or disconnects the tunnel.
func (s *Server) handlePublicSetup(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, URL, Token string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "connect":
		u, err := url.Parse(strings.TrimSpace(in.URL))
		if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || (u.Path != "" && u.Path != "/") || u.RawQuery != "" || strings.ContainsAny(u.Host, " ;'\"") {
			fail(w, 400, "the public address should look like https://files.example.com")
			return
		}
		tok := strings.TrimSpace(in.Token)
		if !tunnelTokenRe.MatchString(tok) {
			fail(w, 400, "that doesn't look like a Cloudflare tunnel token")
			return
		}
		s.audit(ss, r, "public access connect")
		if _, err := s.cmdIn(5*time.Minute, tok+"\n", tunnelTool, "connect"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		if err := os.MkdirAll(filepath.Dir(publicURLCfg), 0o755); err == nil {
			_ = os.WriteFile(publicURLCfg, []byte("https://"+u.Host+"\n"), 0o644)
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "disconnect":
		s.audit(ss, r, "public access disconnect")
		if _, err := s.cmd(60*time.Second, tunnelTool, "disconnect"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	default:
		fail(w, 400, "unknown action")
	}
}

// ---- public side ----

// publicIP trusts Cloudflare's header only for connections from this machine
// (the tunnel client).
func publicIP(r *http.Request) string {
	h, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	if ip := net.ParseIP(h); ip != nil && ip.IsLoopback() {
		if c := net.ParseIP(strings.TrimSpace(r.Header.Get("CF-Connecting-IP"))); c != nil {
			return c.String()
		}
	}
	return h
}

func (s *Server) publicRoutes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /s/{token}", s.pubInfo)
	mux.HandleFunc("GET /s/{token}/get", s.pubGet)
	mux.HandleFunc("POST /s/{token}/get", s.pubGet)
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		pubPage(w, 404, "Not found", "<p>There is nothing here.</p>")
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Cache-Control", "no-store")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("X-Robots-Tag", "noindex, nofollow")
		h.Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
		r.Body = http.MaxBytesReader(w, r.Body, 4096)
		mux.ServeHTTP(w, r)
	})
}

func pubPage(w http.ResponseWriter, code int, title, body string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(code)
	fmt.Fprintf(w, `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>%s</title>
<style>body{font:16px system-ui,sans-serif;background:#0f1419;color:#e6edf3;display:grid;place-items:center;min-height:100vh;margin:0}
main{background:#18202a;border:1px solid #2a3544;border-radius:14px;padding:28px;max-width:420px;width:calc(100%% - 40px)}
h1{font-size:1.2rem;margin:0 0 6px;word-break:break-word}p{color:#9fb0c3;margin:6px 0}input,button{font:inherit;width:100%%;box-sizing:border-box;padding:10px 12px;border-radius:9px;border:1px solid #2a3544;margin-top:12px}
input{background:#0f1419;color:#e6edf3}button{background:#2f81f7;color:#fff;border:0;font-weight:600;cursor:pointer}.err{color:#ff7b72}</style>
<main><h1>%s</h1>%s</main></html>`, html.EscapeString(title), html.EscapeString(title), body)
}

const unavailable = "This link isn't available. It may have expired, reached its download limit, or been withdrawn."

func (s *Server) pubLookup(w http.ResponseWriter, r *http.Request) (link, bool) {
	ip := publicIP(r)
	if s.pubLimiter.blocked(ip) {
		pubPage(w, 429, "Too many attempts", "<p>Please wait a few minutes and try again.</p>")
		return link{}, false
	}
	tok := r.PathValue("token")
	l, ok := s.links.get(tok)
	if !tokenRe.MatchString(tok) || !ok || !l.usable(time.Now()) {
		s.pubLimiter.fail(ip) // guessing tokens is not free
		pubPage(w, 404, "Link unavailable", "<p>"+unavailable+"</p>")
		return link{}, false
	}
	return l, true
}

func humanSize(n int64) string {
	f, u := float64(n), []string{"B", "KB", "MB", "GB", "TB"}
	i := 0
	for f >= 1024 && i < len(u)-1 {
		f /= 1024
		i++
	}
	if i == 0 {
		return fmt.Sprintf("%d B", n)
	}
	return fmt.Sprintf("%.1f %s", f, u[i])
}

func (s *Server) pubInfo(w http.ResponseWriter, r *http.Request) {
	l, ok := s.pubLookup(w, r)
	if !ok {
		return
	}
	kind, extra := "File", ""
	if l.Dir {
		kind = "Folder (downloads as a .zip)"
	} else if p, err := resolveIn(l.Root, l.Rel); err == nil {
		if st, err := os.Stat(p); err == nil {
			extra = " · " + humanSize(st.Size())
		}
	}
	form := `<form method="post" action="/s/` + l.ID + `/get">`
	if l.hasPassword() {
		form += `<input type="password" name="password" placeholder="Password" autocomplete="current-password" required autofocus>`
	}
	form += `<button type="submit">Download</button></form>`
	pubPage(w, 200, l.Name, "<p>"+kind+html.EscapeString(extra)+"</p><p>Available until "+time.Unix(l.Expires, 0).UTC().Format("2 Jan 2006 15:04 UTC")+"</p>"+form)
}

func safeDownloadName(n string) string {
	var b strings.Builder
	for _, r := range n {
		if r < 0x20 || r == 0x7f || strings.ContainsRune(`"\/:*?<>|;`, r) {
			r = '_'
		}
		b.WriteRune(r)
	}
	if b.Len() == 0 {
		return "download"
	}
	return b.String()
}

func (s *Server) pubGet(w http.ResponseWriter, r *http.Request) {
	l, ok := s.pubLookup(w, r)
	if !ok {
		return
	}
	ip := publicIP(r)
	if l.hasPassword() {
		if r.Method != http.MethodPost || !l.checkPassword(r.PostFormValue("password")) {
			if r.Method == http.MethodPost {
				s.pubLimiter.fail(ip)
				pubPage(w, 401, l.Name, `<p class="err">That password isn't right.</p><form method="post" action="/s/`+l.ID+`/get"><input type="password" name="password" placeholder="Password" required autofocus><button type="submit">Download</button></form>`)
				return
			}
			http.Redirect(w, r, "/s/"+l.ID, http.StatusSeeOther)
			return
		}
	}
	real, err := resolveIn(l.Root, l.Rel)
	if err != nil {
		pubPage(w, 404, "Link unavailable", "<p>The file is no longer there.</p>")
		return
	}
	if !l.Dir {
		f, err := os.Open(real)
		if err != nil {
			pubPage(w, 404, "Link unavailable", "<p>The file is no longer there.</p>")
			return
		}
		defer f.Close()
		st, err := f.Stat()
		if err != nil || !st.Mode().IsRegular() {
			pubPage(w, 404, "Link unavailable", "<p>The file is no longer there.</p>")
			return
		}
		// A resumed download (Range from the middle) doesn't use up another count.
		if rg := r.Header.Get("Range"); rg == "" || strings.HasPrefix(rg, "bytes=0-") {
			if !s.links.take(l.ID, time.Now()) {
				pubPage(w, 404, "Link unavailable", "<p>"+unavailable+"</p>")
				return
			}
		}
		name := safeDownloadName(filepath.Base(real))
		ct := mime.TypeByExtension(strings.ToLower(filepath.Ext(name)))
		if ct == "" || strings.HasPrefix(ct, "text/html") || strings.Contains(ct, "javascript") || strings.Contains(ct, "svg") {
			ct = "application/octet-stream"
		}
		w.Header().Set("Content-Type", ct)
		w.Header().Set("Content-Disposition", `attachment; filename="`+name+`"; filename*=UTF-8''`+url.PathEscape(name))
		rc := http.NewResponseController(w)
		_ = rc.SetWriteDeadline(time.Time{})
		http.ServeContent(w, r, name, st.ModTime(), f)
		log.Printf("public download link=%s... ip=%s name=%q", l.ID[:6], ip, name)
		return
	}
	if !s.links.take(l.ID, time.Now()) {
		pubPage(w, 404, "Link unavailable", "<p>"+unavailable+"</p>")
		return
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", `attachment; filename="`+safeDownloadName(l.Name)+`.zip"`)
	_ = http.NewResponseController(w).SetWriteDeadline(time.Time{})
	log.Printf("public folder download link=%s... ip=%s name=%q", l.ID[:6], ip, l.Name)
	zipDir(w, real)
}

// zipDir streams a folder as a zip, leaving out symlinks and special files.
func zipDir(w io.Writer, dir string) {
	zw := zip.NewWriter(w)
	defer zw.Close()
	_ = filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || p == dir {
			return nil
		}
		if d.Type()&fs.ModeSymlink != 0 {
			return nil
		}
		rel, err := filepath.Rel(dir, p)
		if err != nil {
			return nil
		}
		rel = filepath.ToSlash(rel)
		if d.IsDir() {
			_, _ = zw.Create(rel + "/")
			return nil
		}
		if !d.Type().IsRegular() {
			return nil
		}
		f, err := os.Open(p)
		if err != nil {
			return nil
		}
		defer f.Close()
		info, err := f.Stat()
		if err != nil {
			return nil
		}
		hdr, err := zip.FileInfoHeader(info)
		if err != nil {
			return nil
		}
		hdr.Name, hdr.Method = rel, zip.Deflate
		fw, err := zw.CreateHeader(hdr)
		if err != nil {
			return err
		}
		_, err = io.Copy(fw, f)
		return err
	})
}
