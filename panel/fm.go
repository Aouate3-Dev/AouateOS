package main

import (
	"errors"
	"io"
	"io/fs"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
)

// File manager: browse, download, upload, rename and delete inside a fixed set
// of roots (Samba share folders plus a few system locations). Every operation
// names a folder and a plain file name; the folder is resolved with symlinks
// followed and must stay inside its root, and the name itself is never followed,
// so a symlink can't be used to reach or delete anything outside.

const fmMaxUpload = 20 << 30 // 20 GB per request

var fmFixedRoots = []struct{ ID, Name, Path string }{
	{"home", "Home folders", "/home"},
	{"srv", "Server data (/srv)", "/srv"},
	{"mnt", "Mounted drives (/mnt)", "/mnt"},
	{"media", "Removable media (/media)", "/media"},
}

type fmRoot struct{ ID, Name, Path string }

func (s *Server) fmRoots() []fmRoot {
	rs := []fmRoot{}
	if b, err := os.ReadFile(s.cfg.SharesFile); err == nil {
		for _, sh := range parseShares(string(b)) {
			rs = append(rs, fmRoot{"share:" + sh.Name, "Share: " + sh.Name, sh.Path})
		}
	}
	for _, f := range fmFixedRoots {
		if st, err := os.Stat(f.Path); err == nil && st.IsDir() {
			rs = append(rs, fmRoot{f.ID, f.Name, f.Path})
		}
	}
	return rs
}

func (s *Server) fmRoot(id string) (string, bool) {
	for _, r := range s.fmRoots() {
		if r.ID == id {
			return r.Path, true
		}
	}
	return "", false
}

// fmName checks a single file or folder name.
func fmName(n string) bool {
	if n == "" || n == "." || n == ".." || len(n) > 255 || strings.ContainsAny(n, "/\x00") {
		return false
	}
	return !strings.HasPrefix(n, ".aouateos-upload-")
}

// fmDir finds the real folder for (root, path) and the root's real path.
func (s *Server) fmDir(root, rel string) (dir, realRoot string, err error) {
	rp, ok := s.fmRoot(root)
	if !ok {
		return "", "", errors.New("no such location")
	}
	realRoot, err = filepath.EvalSymlinks(rp)
	if err != nil {
		return "", "", errors.New("that location isn't available")
	}
	dir, err = resolveIn(rp, cleanRel(rel))
	if err != nil {
		return "", "", err
	}
	if st, err := os.Stat(dir); err != nil || !st.IsDir() {
		return "", "", errors.New("not a folder")
	}
	return dir, realRoot, nil
}

// chownLike gives a new file the owner of its folder, so files made through the
// panel in someone's home folder don't end up owned by root.
func chownLike(path, dir string) {
	if st, err := os.Stat(dir); err == nil {
		if sys, ok := st.Sys().(*syscall.Stat_t); ok {
			_ = os.Lchown(path, int(sys.Uid), int(sys.Gid))
		}
	}
}

type fmEntry struct {
	Name string `json:"name"`
	Dir  bool   `json:"dir"`
	Link bool   `json:"link"`
	Size int64  `json:"size"`
	Time int64  `json:"time"`
	Mode string `json:"mode"`
}

func (s *Server) handleFM(w http.ResponseWriter, r *http.Request, ss *session) {
	root := r.URL.Query().Get("root")
	if root == "" {
		type rv struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		}
		out := []rv{}
		for _, x := range s.fmRoots() {
			out = append(out, rv{x.ID, x.Name})
		}
		writeJSON(w, 200, map[string]any{"roots": out})
		return
	}
	rel := cleanRel(r.URL.Query().Get("path"))
	dir, _, err := s.fmDir(root, rel)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		fail(w, 400, "can't open that folder")
		return
	}
	list := []fmEntry{}
	for _, e := range ents {
		info, err := e.Info()
		if err != nil {
			continue
		}
		link := e.Type()&fs.ModeSymlink != 0
		list = append(list, fmEntry{Name: e.Name(), Dir: e.IsDir(), Link: link, Size: info.Size(), Time: info.ModTime().Unix(), Mode: info.Mode().Perm().String()})
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].Dir != list[j].Dir {
			return list[i].Dir
		}
		return strings.ToLower(list[i].Name) < strings.ToLower(list[j].Name)
	})
	writeJSON(w, 200, map[string]any{"root": root, "path": rel, "entries": list})
}

func (s *Server) handleFMDownload(w http.ResponseWriter, r *http.Request, ss *session) {
	root, rel := r.URL.Query().Get("root"), cleanRel(r.URL.Query().Get("path"))
	p, ok := s.fmRoot(root)
	if !ok {
		fail(w, 404, "no such location")
		return
	}
	real, err := resolveIn(p, rel)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	f, err := os.Open(real)
	if err != nil {
		fail(w, 404, "can't open that file")
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() {
		fail(w, 400, "only files can be downloaded")
		return
	}
	s.audit(ss, r, "files download "+root+":"+rel)
	h := w.Header()
	h.Set("Content-Type", "application/octet-stream")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Content-Security-Policy", "sandbox")
	h.Set("Content-Disposition", "attachment; filename*=UTF-8''"+urlPathEscape(filepath.Base(real)))
	http.ServeContent(w, r, "", st.ModTime(), f)
}

func urlPathEscape(s string) string {
	const hex = "0123456789ABCDEF"
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("-._~", c) >= 0 {
			b.WriteByte(c)
		} else {
			b.WriteByte('%')
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&15])
		}
	}
	return b.String()
}

func (s *Server) handleFMOp(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Root, Path, Action, Name, To string
		Recursive                    bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	dir, _, err := s.fmDir(in.Root, in.Path)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	tag := in.Root + ":" + cleanRel(in.Path) + "/" + in.Name
	switch in.Action {
	case "mkdir":
		if !fmName(in.Name) {
			fail(w, 400, "That name isn't allowed")
			return
		}
		s.audit(ss, r, "files mkdir "+tag)
		target := filepath.Join(dir, in.Name)
		if err := os.Mkdir(target, 0o755); err != nil {
			fail(w, 400, errText(err))
			return
		}
		chownLike(target, dir)
	case "rename":
		if !fmName(in.Name) || !fmName(in.To) {
			fail(w, 400, "That name isn't allowed")
			return
		}
		s.audit(ss, r, "files rename "+tag+" -> "+in.To)
		from, to := filepath.Join(dir, in.Name), filepath.Join(dir, in.To)
		if _, err := os.Lstat(from); err != nil {
			fail(w, 404, "no such file")
			return
		}
		if _, err := os.Lstat(to); err == nil {
			fail(w, 409, "Something with that name already exists")
			return
		}
		if err := os.Rename(from, to); err != nil {
			fail(w, 400, errText(err))
			return
		}
	case "delete":
		if !fmName(in.Name) {
			fail(w, 400, "That name isn't allowed")
			return
		}
		target := filepath.Join(dir, in.Name)
		st, err := os.Lstat(target)
		if err != nil {
			fail(w, 404, "no such file")
			return
		}
		s.audit(ss, r, "files delete "+tag)
		if st.IsDir() && in.Recursive {
			err = os.RemoveAll(target) // RemoveAll doesn't follow symlinks inside
		} else {
			err = os.Remove(target) // a symlink is removed itself, never its target
		}
		if err != nil {
			if st.IsDir() && !in.Recursive {
				fail(w, 409, "That folder isn't empty")
			} else {
				fail(w, 400, errText(err))
			}
			return
		}
	default:
		fail(w, 400, "bad action")
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func errText(err error) string {
	var pe *fs.PathError
	if errors.As(err, &pe) {
		err = pe.Err
	}
	switch {
	case errors.Is(err, fs.ErrExist):
		return "Something with that name already exists"
	case errors.Is(err, fs.ErrPermission):
		return "Not allowed"
	}
	return err.Error()
}

func (s *Server) handleFMUpload(w http.ResponseWriter, r *http.Request, ss *session) {
	dir, _, err := s.fmDir(r.URL.Query().Get("root"), r.URL.Query().Get("path"))
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	mr, err := r.MultipartReader()
	if err != nil {
		fail(w, 400, "not an upload")
		return
	}
	saved := []string{}
	for {
		part, err := mr.NextPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			fail(w, 400, "the upload was interrupted")
			return
		}
		name := part.FileName()
		if name == "" {
			continue
		}
		name = filepath.Base(strings.ReplaceAll(name, "\\", "/"))
		if !fmName(name) {
			fail(w, 400, "That file name isn't allowed: "+name)
			return
		}
		if err := s.fmSavePart(dir, name, part); err != nil {
			fail(w, 400, errText(err))
			return
		}
		saved = append(saved, name)
		s.audit(ss, r, "files upload "+r.URL.Query().Get("root")+":"+cleanRel(r.URL.Query().Get("path"))+"/"+name)
	}
	writeJSON(w, 200, map[string]any{"saved": saved})
}

func (s *Server) fmSavePart(dir, name string, part *multipart.Part) error {
	target := filepath.Join(dir, name)
	if _, err := os.Lstat(target); err == nil {
		return fs.ErrExist // never overwrite, and never write through a symlink
	}
	tmp, err := os.CreateTemp(dir, ".aouateos-upload-*")
	if err != nil {
		return err
	}
	ok := false
	defer func() {
		if !ok {
			tmp.Close()
			os.Remove(tmp.Name())
		}
	}()
	if _, err := io.Copy(tmp, part); err != nil {
		return err
	}
	if err := tmp.Chmod(0o644); err != nil {
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	chownLike(tmp.Name(), dir)
	// Link(2) fails if the name appeared meanwhile, so a race can't overwrite anything.
	if err := os.Link(tmp.Name(), target); err != nil {
		return err
	}
	ok = true
	_ = os.Remove(tmp.Name())
	return nil
}
