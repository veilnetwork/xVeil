// Package desktopupdate authenticates public desktop payloads independently
// of their distribution. A network response cannot configure the trust set.
package desktopupdate

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"
)

const MaxBytes = 512 << 20
const MaxUnpacked = 1536 << 20
const Path = "/xveil/v1/"

var Target = runtime.GOOS + "-" + runtime.GOARCH
var semver = regexp.MustCompile(`^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$`)
var digest = regexp.MustCompile(`^[0-9a-f]{64}$`)
var ErrInvalid = errors.New("invalid or untrusted desktop release")
var ErrUnreachable = errors.New("no verified release available")

func Version(s string) int64 {
	if !semver.MatchString(s) {
		return -1
	}
	var version int64
	for _, part := range strings.Split(s, ".") {
		n, _ := strconv.Atoi(part)
		if n >= 1000000 {
			return -1
		}
		version = version*1000000 + int64(n)
	}
	return version
}

//go:embed developer.pub
var developer string

const repo = "https://github.com/veilnetwork/xVeil/releases/"
const latestURL = "https://api.github.com/repos/veilnetwork/xVeil/releases/latest"

type Request struct {
	Peers []string `json:"peers"`
}

type Manifest struct {
	Version string `json:"version"`
	Target  string `json:"target"`
	Size    int64  `json:"size"`
	SHA256  string `json:"sha256"`

	Signatures map[string]string `json:"signatures"`
}

func (m Manifest) Payload() []byte {
	return fmt.Appendf(nil, "network.veil.xveil/desktop-update/1\n%s\n%s\n%d\n%s\n", m.Target, m.Version, m.Size, m.SHA256)
}

func (m Manifest) Verified() bool {
	id := strings.TrimSpace(developer)
	if !digest.MatchString(id) || m.Target != Target || Version(m.Version) < 0 || m.Size < 1 || m.Size > MaxBytes || !digest.MatchString(m.SHA256) || len(m.Signatures) != 1 {
		return false
	}
	key, _ := hex.DecodeString(id)
	sig, e := hex.DecodeString(m.Signatures[id])
	return e == nil && ed25519.Verify(key, m.Payload(), sig)
}

func Mirror(s string) bool {
	u, e := url.Parse(s)
	if e != nil || u.User != nil || u.Opaque != "" || u.Host == "" || s != u.Scheme+"://"+u.Host || (u.Scheme != "http" && u.Scheme != "https") {
		return false
	}
	ip, e := netip.ParseAddr(u.Hostname())
	if e != nil || ip.Zone() != "" || ip.Is4In6() {
		return false
	}
	port, e := strconv.Atoi(u.Port())
	if e != nil || port < 1 || port > 65535 {
		return false
	}
	if !ip.Is4() || port < 1024 || u.Scheme != "http" {
		return false
	}

	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.IsLinkLocalUnicast() {
		return false
	}
	for _, prefix := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4"} {
		if netip.MustParsePrefix(prefix).Contains(ip) {
			return false
		}
	}
	return true
}

var client = func() *http.Client {
	return &http.Client{Transport: &http.Transport{DisableCompression: true, DisableKeepAlives: true, MaxResponseHeaderBytes: 16384, ResponseHeaderTimeout: 6 * time.Second, DialContext: (&net.Dialer{Timeout: 4 * time.Second}).DialContext}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

func response(ctx context.Context, s string) (*http.Response, error) {
	request, err := http.NewRequestWithContext(ctx, "GET", s, nil)
	if err != nil {
		return nil, err
	}
	c := client()
	if s == latestURL || strings.HasPrefix(s, repo+"download/") {
		c.CheckRedirect = func(r *http.Request, via []*http.Request) error {
			if len(via) > 3 || r.URL.Scheme != "https" || r.URL.User != nil || (r.URL.Host != "release-assets.githubusercontent.com" && r.URL.Host != "objects.githubusercontent.com") {
				return ErrInvalid
			}
			return nil
		}
	}
	resp, err := c.Do(request)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != 200 {
		resp.Body.Close()
		return nil, ErrUnreachable
	}
	return resp, nil
}
func readJSON(ctx context.Context, address string, limit int64, dest any) error {
	resp, e := response(ctx, address)
	if e != nil {
		return e
	}
	defer resp.Body.Close()
	buf, e := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if e != nil || int64(len(buf)) > limit || json.Unmarshal(buf, dest) != nil {
		return ErrInvalid
	}
	return nil
}

type release struct {
	Tag        string `json:"tag_name"`
	Draft      bool   `json:"draft"`
	Prerelease bool   `json:"prerelease"`
}

func (r release) version(current string) (string, error) {
	v, ok := strings.CutPrefix(r.Tag, "v")
	if !ok || r.Draft || r.Prerelease || Version(current) < 0 || Version(v) < Version(current) {
		return "", ErrInvalid
	}
	if v == current {
		return "", nil
	}
	return v, nil
}
func assetURL(version, name string) string { return repo + "download/v" + version + "/" + name }

// The latest stable tag and the signed manifest always come from GitHub.
// A peer never chooses a version, digest, signing key, URL or executable.
func Find(ctx context.Context, current string) (Manifest, error) {
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	var r release
	if e := readJSON(ctx, latestURL, 1<<20, &r); e != nil {
		return Manifest{}, e
	}
	v, e := r.version(current)
	if e != nil || v == "" {
		return Manifest{}, e
	}
	var m Manifest
	if e = readJSON(ctx, assetURL(v, Target+".json"), 16384, &m); e != nil || m.Version != v || !m.Verified() {
		return Manifest{}, ErrInvalid
	}
	return m, nil
}
func Download(ctx context.Context, folder string, m Manifest, peers []string) (string, error) {
	if !m.Verified() {
		return "", ErrInvalid
	}
	// Bound total peer latency and always reserve time for the official asset.
	peerCtx, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	for _, s := range peers {
		if peerCtx.Err() != nil {
			break
		}
		if !Mirror(s) {
			continue
		}
		if file, e := download(peerCtx, folder, m, s+Path+m.SHA256+".zip"); e == nil {
			return file, nil
		}
	}
	return download(ctx, folder, m, assetURL(m.Version, m.SHA256+".zip"))
}
func download(ctx context.Context, folder string, m Manifest, s string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Minute)
	defer cancel()
	resp, e := response(ctx, s)
	if e != nil {
		return "", e
	}
	defer resp.Body.Close()
	if resp.ContentLength >= 0 && resp.ContentLength != m.Size {
		return "", ErrInvalid
	}
	f, e := os.CreateTemp(folder, "download-*")
	if e != nil {
		return "", e
	}
	h := sha256.New()
	n, e := io.Copy(io.MultiWriter(f, h), io.LimitReader(resp.Body, m.Size+1))
	if e == nil {
		e = f.Sync()
	}
	ce := f.Close()
	if e != nil || ce != nil || n != m.Size || hex.EncodeToString(h.Sum(nil)) != m.SHA256 {
		os.Remove(f.Name())
		return "", ErrInvalid
	}
	return f.Name(), nil
}
