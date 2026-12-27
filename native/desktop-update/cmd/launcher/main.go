// The launcher owns private, versioned directories. It never writes to the
// running bundle, changes a profile or runs an installer with elevation.
package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	update "xveil.local/desktopupdate"
)

var baseVersion string // injected from pubspec.yaml by the packager
type bundle struct {
	Version string `json:"version"`
	Name    string `json:"name"`
}
type session struct {
	mu          sync.Mutex
	token, root string
	current     bundle
	pending     bundle

	armed   bool
	ready   chan struct{}
	started bool
	active  bool
	cancel  context.CancelFunc
}

func (s *session) discard() {
	if safeBundle.MatchString(s.pending.Name) && s.pending.Name != s.current.Name {
		os.RemoveAll(filepath.Join(s.root, s.pending.Name))
	}
	s.pending = bundle{}
	s.armed = false
}
func (s *session) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" || r.Header.Get("Authorization") != "Bearer "+s.token || r.Header.Get("Origin") != "" {
		http.Error(w, "denied", 403)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/json")
	r.Body = http.MaxBytesReader(w, r.Body, 16384)
	var req struct {
		update.Request
		Version string `json:"version"`
	}
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	if decoder.Decode(&req) != nil {
		http.Error(w, "invalid", 400)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	reply := func(state, version string) {
		_ = json.NewEncoder(w).Encode(map[string]string{"status": state, "version": version, "target": update.Target})
	}
	switch r.URL.Path {
	case "/ready":
		if req.Version != s.current.Version {
			reply("mismatch", "")
			return
		}
		if !s.started {
			s.started = true
			close(s.ready)
		}
		reply("ready", s.current.Version)
	case "/cancel":
		if s.cancel != nil {
			s.cancel()
		}
		s.discard()
		reply("cancelled", "")
	case "/restart":
		if !s.started || s.active || s.pending.Name == "" || req.Version != s.pending.Version {
			reply("unavailable", "")
			return
		}
		s.armed = true
		reply("restart", req.Version)
	case "/check":
		if !s.started || s.active || s.armed || len(req.Peers) > 8 || s.current.Version != req.Version {
			reply("unavailable", "")
			return
		}
		s.discard()
		s.active = true
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Minute)
		s.cancel = cancel
		s.mu.Unlock()
		m, e := update.Find(ctx, s.current.Version)
		var stage string
		if e == nil && m.Version != "" {
			var archive string
			archive, e = update.Download(ctx, s.root, m, req.Peers)
			if e == nil {
				stage, e = update.Stage(s.root, archive)
				os.Remove(archive)
			}
		}
		s.mu.Lock()
		s.active = false
		s.cancel = nil
		defer cancel()
		if e != nil || ctx.Err() != nil || stage != "" && !m.Verified() {
			if stage != "" {
				os.RemoveAll(stage)
			}
			reply("unavailable", "")
			return
		}
		if m.Version == "" {
			reply("current", s.current.Version)
			return
		}
		s.pending = bundle{m.Version, filepath.Base(stage)}

		reply("downloaded", m.Version)
	default:
		http.NotFound(w, r)
	}
}

var safeBundle = regexp.MustCompile(`^bundle-[0-9]{1,20}$`)

func active(root string) bundle {
	fallback := bundle{baseVersion, ""}
	var b bundle
	data, e := os.ReadFile(filepath.Join(root, "current.json"))
	if e != nil || json.Unmarshal(data, &b) != nil || !safeBundle.MatchString(b.Name) || update.Version(b.Version) <= update.Version(baseVersion) {
		return fallback
	}
	dir := filepath.Join(root, b.Name)
	info, e := os.Lstat(dir)
	if e != nil || !info.IsDir() || update.CheckTree(dir) != nil {
		return fallback
	}
	return b
}
func commit(root string, b bundle) error {
	// The OS releases ownership even if the machine restarts mid-commit.
	// Keep the lock file in place so competing launchers lock the same inode.
	lock, err := activationLock(filepath.Join(root, "activation.lock"))
	if err != nil {
		return err
	}
	defer lock.Close()
	if update.Version(active(root).Version) >= update.Version(b.Version) {
		return update.ErrInvalid
	}
	f, e := os.CreateTemp(root, "pointer-")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	if e = json.NewEncoder(f).Encode(b); e == nil {
		e = f.Sync()
	}
	ce := f.Close()
	if e != nil {
		return e
	}
	if ce != nil {
		return ce
	}
	return os.Rename(f.Name(), filepath.Join(root, "current.json"))
}

func run(base, root string, current bundle, trial bool, args []string) (next bundle, healthy bool, err error) {
	listener, e := net.Listen("tcp4", "127.0.0.1:0")
	if e != nil {
		return bundle{}, false, e
	}
	defer listener.Close()
	token := make([]byte, 32)
	if _, e = rand.Read(token); e != nil {
		return bundle{}, false, e
	}
	s := &session{token: hex.EncodeToString(token), root: root, current: current, ready: make(chan struct{})}
	server := &http.Server{Handler: s, ReadTimeout: 10 * time.Second, ReadHeaderTimeout: 4 * time.Second, IdleTimeout: 10 * time.Second, MaxHeaderBytes: 8192}
	go server.Serve(listener)
	defer func() {
		server.Close()
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.cancel != nil {
			s.cancel()
		}
		if next.Name == "" {
			s.discard()
		}
	}()
	dir := base
	if current.Name != "" {
		dir = filepath.Join(root, current.Name)
	}
	app := exec.Command(filepath.Join(dir, update.Entrypoint()), args...)
	app.Dir = dir
	app.Stdout = os.Stdout
	app.Stderr = os.Stderr
	app.Env = append(os.Environ(), "XVEIL_DESKTOP_HOST="+strings.TrimPrefix(listener.Addr().String(), "127.0.0.1:")+":"+s.token)
	if e = app.Start(); e != nil {
		return bundle{}, false, e
	}
	done := make(chan error, 1)
	go func() { done <- app.Wait() }()
	select {
	case err = <-done:
		return bundle{}, false, err
	case <-s.ready:
	case <-time.After(90 * time.Second):
		// Never terminate a process that might have a profile open.
		err = <-done
		return bundle{}, false, err
	}
	if trial {
		select {
		case err = <-done:
			return bundle{}, false, err
		case <-time.After(5 * time.Second):
		}
		// Crash or machine restart before this point leaves current.json untouched.
		if e = commit(root, current); e != nil {
			<-done
			return bundle{}, true, e
		}
	}
	err = <-done
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cancel != nil {
		s.cancel()
	}
	if err == nil && s.armed && s.pending.Name != "" {
		next = s.pending
	}
	return next, true, err
}

func start() error {
	binary, e := os.Executable()
	if e != nil {
		return e
	}
	binary, e = filepath.EvalSymlinks(binary)
	if e != nil {
		return e
	}
	base := filepath.Dir(binary)
	if filepath.Base(base) == "MacOS" && filepath.Base(filepath.Dir(base)) == "Contents" {
		base = filepath.Dir(filepath.Dir(filepath.Dir(base)))
	}
	config, e := os.UserConfigDir()
	if e != nil {
		return e
	}
	id := sha256.Sum256([]byte(base))
	root := filepath.Join(config, "xveil-desktop", hex.EncodeToString(id[:12]))
	if e = os.MkdirAll(root, 0700); e != nil {
		return e
	}
	if info, e := os.Lstat(root); e != nil || !info.IsDir() || info.Mode().Perm()&0022 != 0 && filepath.Separator != '\\' {
		return update.ErrInvalid
	}
	current := active(root)
	args := os.Args[1:]
	trial := false
	for {
		next, healthy, e := run(base, root, current, trial, args)
		if trial && !healthy {
			if safeBundle.MatchString(current.Name) && active(root).Name != current.Name {
				os.RemoveAll(filepath.Join(root, current.Name))
			}
			// Re-open the last working build exactly once, with no profile arguments.
			_, _, rollbackErr := run(base, root, active(root), false, nil)
			return rollbackErr
		}
		if e != nil || next.Name == "" {
			return e
		}
		current = next
		trial = true
		args = nil
	}
}
func main() {
	if e := start(); e != nil {
		fmt.Fprintln(os.Stderr, "xVeil desktop launch failed")
		os.Exit(1)
	}
}
