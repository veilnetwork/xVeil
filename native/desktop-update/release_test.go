package desktopupdate

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"testing"
)

func fixture(t *testing.T, data string) Manifest {
	old := developer
	t.Cleanup(func() { developer = old })
	m := Manifest{Version: "1.2.10", Target: Target, Size: int64(len(data)), SHA256: fmt.Sprintf("%x", sha256.Sum256([]byte(data))), Signatures: map[string]string{}}
	pub, key, e := ed25519.GenerateKey(nil)
	if e != nil {
		t.Fatal(e)
	}
	developer = hex.EncodeToString(pub)
	m.Signatures[developer] = hex.EncodeToString(ed25519.Sign(key, m.Payload()))
	return m
}
func TestTrust(t *testing.T) {
	m := fixture(t, "payload")
	if !m.Verified() {
		t.Fatal("validity")
	}
	for _, edit := range []func(*Manifest){
		func(m *Manifest) { m.Target += "x" }, func(m *Manifest) { m.Version = "1.3.0" }, func(m *Manifest) { m.Size++ }, func(m *Manifest) { m.SHA256 = strings.Repeat("0", 64) },
	} {
		copy := m
		edit(&copy)
		if copy.Verified() {
			t.Fatal("tampering")
		}
	}
	fixture(t, "other")
	if m.Verified() {
		t.Fatal("foreign key")
	}
}

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestGitHubOnly(t *testing.T) {
	m := fixture(t, "payload")
	original := client
	t.Cleanup(func() { client = original })
	peer := "http://8.8.8.8:8080"
	calls := []string{}
	tag := "v1.2.10"
	client = func() *http.Client {
		c := original()
		c.Transport = transport(func(r *http.Request) (*http.Response, error) {
			url := r.URL.String()
			calls = append(calls, url)
			var b []byte
			switch url {
			case latestURL:
				b, _ = json.Marshal(release{Tag: tag})
			case assetURL(m.Version, Target+".json"):
				b, _ = json.Marshal(m)
			case peer + Path + m.SHA256 + ".zip":
				b = []byte("PAYLOAD")
			case assetURL(m.Version, m.SHA256+".zip"):
				b = []byte("payload")
			default:
				t.Fatal(url)
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(b)), ContentLength: int64(len(b))}, nil
		})
		return c
	}
	ctx := context.Background()
	if _, e := Find(ctx, "1.2.11"); e == nil {
		t.Fatal("stale")
	}
	if v, e := Find(ctx, m.Version); e != nil || v.Version != "" {
		t.Fatal("same version")
	}
	latest, e := Find(ctx, "1.2.9")
	if e != nil || latest.Version != m.Version {
		t.Fatal(e)
	}
	file, e := Download(ctx, t.TempDir(), m, []string{peer})
	if e != nil {
		t.Fatal(e)
	}
	if b, e := os.ReadFile(file); e != nil || string(b) != "payload" {
		t.Fatal(e)
	}
	if len(calls) != 6 || !strings.HasPrefix(calls[4], peer+"/") || !strings.HasPrefix(calls[5], repo) {
		t.Fatal(calls)
	}
	m.Signatures = nil
	if _, e := Find(ctx, "1.2.9"); e == nil {
		t.Fatal("unsigned manifest")
	}
	for _, v := range []string{"http://10.0.0.1:8000", "http://169.254.169.254:8000", "http://127.0.0.1:8000", "http://8.8.8.8:80", "http://[::1]:8080"} {
		if Mirror(v) {
			t.Fatal(v)
		}
	}
}
func TestPaths(t *testing.T) {
	for _, name := range []string{"../outside", "/tmp/x", "a/../x", "C:/file", "a\\b", "x.", "x ", "x:foo"} {
		var buf bytes.Buffer
		writer := zip.NewWriter(&buf)
		w, e := writer.Create(name)
		if e != nil {
			t.Fatal(e)
		}
		w.Write([]byte("hi"))
		writer.Close()
		r, e := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
		if e == nil && extract(r, t.TempDir()) == nil {
			t.Fatal(name)
		}
	}
}
