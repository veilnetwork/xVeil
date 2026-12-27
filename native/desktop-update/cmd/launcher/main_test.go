package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
	update "xveil.local/desktopupdate"
)

func TestMain(m *testing.M) {
	version := os.Getenv("XVEIL_TEST_CHILD_VERSION")
	if version == "" {
		os.Exit(m.Run())
	}
	addr, token, _ := strings.Cut(os.Getenv("XVEIL_DESKTOP_HOST"), ":")
	post := func(path, v string) {
		b, _ := json.Marshal(map[string]string{"version": v})
		request, _ := http.NewRequest("POST", "http://127.0.0.1:"+addr+"/"+path, bytes.NewReader(b))
		request.Header.Set("Authorization", "Bearer "+token)
		response, e := http.DefaultClient.Do(request)
		if e != nil {
			os.Exit(3)
		}
		response.Body.Close()
	}
	post("ready", version)
	if os.Getenv("XVEIL_TEST_HEALTHY") == "1" {
		time.Sleep(5500 * time.Millisecond)
	}
	os.Exit(0)
}

func TestTrial(t *testing.T) {
	root := t.TempDir()
	baseVersion = "1.0.0"
	target := bundle{"1.0.1", "bundle-123"}
	dest := filepath.Join(root, target.Name, update.Entrypoint())
	if e := os.MkdirAll(filepath.Dir(dest), 0700); e != nil {
		t.Fatal(e)
	}
	self, _ := os.Executable()
	data, e := os.ReadFile(self)
	if e != nil {
		t.Fatal(e)
	}
	if e = os.WriteFile(dest, data, 0700); e != nil {
		t.Fatal(e)
	}
	t.Setenv("XVEIL_TEST_CHILD_VERSION", target.Version)
	t.Setenv("XVEIL_TEST_HEALTHY", "0")
	if _, ok, e := run(root, root, target, true, nil); ok || e != nil {
		t.Fatal("early exit", ok, e)
	}
	if _, e := os.Stat(filepath.Join(root, "current.json")); !os.IsNotExist(e) {
		t.Fatal("committed on early exit")
	}
	t.Setenv("XVEIL_TEST_HEALTHY", "1")
	if _, ok, e := run(root, root, target, true, nil); !ok || e != nil {
		t.Fatal("healthy", ok, e)
	}
	data, e = os.ReadFile(filepath.Join(root, "current.json"))
	var b bundle
	if e != nil || json.Unmarshal(data, &b) != nil || b != target {
		t.Fatal("missing commit", e)
	}
}
func TestControl(t *testing.T) {
	root := t.TempDir()
	s := session{root: root, token: "test", current: bundle{"1.0.0", ""}, pending: bundle{"1.1.0", "bundle-123"}, started: true}
	call := func(path, token string) {
		req := httptest.NewRequest("POST", path, strings.NewReader(`{"version":"1.1.0"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		s.ServeHTTP(httptest.NewRecorder(), req)
	}
	call("/restart", "invalid")
	if s.armed {
		t.Fatal("unauthorized")
	}
	call("/restart", "test")
	if !s.armed {
		t.Fatal("not armed")
	}
	call("/cancel", "test")
	if s.armed || s.pending.Name != "" {
		t.Fatal("cancel")
	}
}

func TestCommitAfterInterruptedActivation(t *testing.T) {
	root := t.TempDir()
	// Older launchers could leave this directory behind on power loss.
	if err := os.Mkdir(filepath.Join(root, "activating"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := commit(root, bundle{"1.0.2", "bundle-234"}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "current.json")); err != nil {
		t.Fatal(err)
	}
}

func TestOnlyOneActivationOwner(t *testing.T) {
	root := t.TempDir()
	lock, err := activationLock(filepath.Join(root, "activation.lock"))
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	b := bundle{"1.0.2", "bundle-234"}
	if err = commit(root, b); err == nil {
		t.Fatal("concurrent activation")
	}
	if _, err = os.Stat(filepath.Join(root, "current.json")); !os.IsNotExist(err) {
		t.Fatal("pointer changed")
	}
	if err = lock.Close(); err != nil {
		t.Fatal(err)
	}
	if err = commit(root, b); err != nil {
		t.Fatal(err)
	}
}
