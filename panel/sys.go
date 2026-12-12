package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"
)

// execRun runs one fixed command (never through a shell) and returns its
// standard output. On failure the error carries the command's stderr.
func execRun(ctx context.Context, stdin, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = append(os.Environ(), "LC_ALL=C", "DEBIAN_FRONTEND=noninteractive")
	if stdin != "" {
		cmd.Stdin = strings.NewReader(stdin)
	}
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(errb.String())
		if msg == "" {
			msg = strings.TrimSpace(out.String())
		}
		if len(msg) > 600 {
			msg = msg[:600]
		}
		if msg == "" {
			msg = err.Error()
		}
		return out.String(), errors.New(msg)
	}
	return out.String(), nil
}

func (s *Server) cmd(timeout time.Duration, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	return s.run(ctx, "", name, args...)
}

func (s *Server) cmdIn(timeout time.Duration, stdin, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	return s.run(ctx, stdin, name, args...)
}

// ---- long-running jobs (updates, app installs, backups) ----

type job struct {
	ID      string
	Title   string
	Kind    string
	mu      sync.Mutex
	buf     bytes.Buffer
	Done    bool
	RC      int
	Started time.Time
}

type jobStore struct {
	mu   sync.Mutex
	jobs map[string]*job
	// command builds the process for a job; tests replace it so no real tool runs.
	command func(name string, args ...string) *exec.Cmd
}

func newJobStore() *jobStore {
	return &jobStore{jobs: map[string]*job{}, command: exec.Command}
}

func (j *job) Write(p []byte) (int, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.buf.Len() < 2<<20 {
		j.buf.Write(p)
	}
	return len(p), nil
}

// start runs name args in the background. Only one job per kind at a time.
func (js *jobStore) start(kind, title string, name string, args ...string) (*job, error) {
	js.mu.Lock()
	defer js.mu.Unlock()
	for id, j := range js.jobs {
		j.mu.Lock()
		done, started := j.Done, j.Started
		j.mu.Unlock()
		if done && time.Since(started) > time.Hour {
			delete(js.jobs, id)
		}
		if !done && j.Kind == kind {
			return nil, fmt.Errorf("%s is already running", j.Title)
		}
	}
	j := &job{ID: randToken(9), Title: title, Kind: kind, Started: time.Now()}
	js.jobs[j.ID] = j
	go func() {
		cmd := js.command(name, args...)
		cmd.Env = append(os.Environ(), "LC_ALL=C", "DEBIAN_FRONTEND=noninteractive")
		cmd.Stdout, cmd.Stderr = j, j
		err := cmd.Run()
		j.mu.Lock()
		defer j.mu.Unlock()
		j.Done = true
		if err != nil {
			j.RC = 1
			var ee *exec.ExitError
			if errors.As(err, &ee) {
				j.RC = ee.ExitCode()
			}
			fmt.Fprintf(&j.buf, "\n[failed: %v]\n", err)
		}
	}()
	return j, nil
}

func (s *Server) handleJob(w http.ResponseWriter, r *http.Request, ss *session) {
	s.jobs.mu.Lock()
	j := s.jobs.jobs[r.PathValue("id")]
	s.jobs.mu.Unlock()
	if j == nil {
		fail(w, 404, "no such job")
		return
	}
	from, _ := strconv.Atoi(r.URL.Query().Get("from"))
	j.mu.Lock()
	defer j.mu.Unlock()
	b := j.buf.Bytes()
	if from < 0 || from > len(b) {
		from = 0
	}
	writeJSON(w, 200, map[string]any{"title": j.Title, "output": string(b[from:]), "next": len(b), "done": j.Done, "rc": j.RC})
}

func (s *Server) startJob(w http.ResponseWriter, r *http.Request, ss *session, kind, title, name string, args ...string) {
	s.audit(ss, r, "job "+title)
	j, err := s.jobs.start(kind, title, name, args...)
	if err != nil {
		fail(w, 409, err.Error())
		return
	}
	writeJSON(w, 200, map[string]string{"job": j.ID})
}

// readJSON decodes a small request body.
func readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	dec := jsonDecoder(r.Body)
	if err := dec.Decode(v); err != nil && err != io.EOF {
		fail(w, 400, "bad request")
		return false
	}
	return true
}
