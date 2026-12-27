// Operator commands for offline signing and public distribution. A mirror
// only needs zip files. It never needs a signing key.
package main

import (
	"archive/zip"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"

	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"

	update "xveil.local/desktopupdate"
)

func writeNew(name string, data []byte) error {
	f, e := os.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return e
	}
	_, e = f.Write(data)
	if e == nil {
		e = f.Sync()
	}
	ce := f.Close()
	if e != nil {
		return e
	}
	return ce
}

var platform = regexp.MustCompile(`^(linux|windows|darwin)-(amd64|arm64)$`)

func pack(dir, dest, version string) error {
	if !platform.MatchString(update.Target) || strings.HasPrefix(update.Target, "darwin-") && runtime.GOOS != "darwin" {
		return update.ErrInvalid
	}
	if update.Version(version) < 0 {
		return update.ErrInvalid
	}
	dir, e := filepath.Abs(dir)
	if e != nil {
		return e
	}
	if e = update.CheckTree(dir); e != nil {
		return e
	}
	dest, e = filepath.Abs(dest)
	if e != nil {
		return e
	}
	if rel, e := filepath.Rel(dir, dest); e == nil && filepath.IsLocal(rel) {
		return errors.New("output must be outside the clean release tree")
	}
	if e = os.MkdirAll(dest, 0700); e != nil {
		return e
	}
	f, e := os.CreateTemp(dest, "pack-*")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	defer f.Close()
	h := sha256.New()
	zw := zip.NewWriter(io.MultiWriter(f, h))
	e = filepath.WalkDir(dir, func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		hdr, err := zip.FileInfoHeader(info)
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(dir, name)
		if err != nil {
			return err
		}
		hdr.Name = filepath.ToSlash(rel)
		hdr.Method = zip.Deflate
		out, err := zw.CreateHeader(hdr)
		if err != nil {
			return err
		}
		if info.Mode()&fs.ModeSymlink != 0 {
			target, e := os.Readlink(name)
			if e != nil {
				return e
			}
			_, err = io.WriteString(out, target)
			return err
		}
		if !info.Mode().IsRegular() {
			return update.ErrInvalid
		}
		in, err := os.Open(name)
		if err != nil {
			return err
		}
		defer in.Close()
		_, err = io.Copy(out, in)
		return err
	})
	if e != nil {
		return e
	}
	if e = zw.Close(); e != nil {
		return e
	}
	info, e := f.Stat()
	if e != nil {
		return e
	}
	if e = f.Close(); e != nil {
		return e
	}
	if info.Size() > update.MaxBytes {
		return update.ErrInvalid
	}
	staged, e := update.Stage(dest, f.Name())
	if e != nil {
		return e
	}
	if e = os.RemoveAll(staged); e != nil {
		return e
	}
	m := update.Manifest{Target: update.Target, Version: version, Size: info.Size(), SHA256: hex.EncodeToString(h.Sum(nil)), Signatures: map[string]string{}}
	if e = os.Rename(f.Name(), filepath.Join(dest, m.SHA256+".zip")); e != nil {
		return e
	}
	data, e := json.Marshal(m)
	if e != nil {
		return e
	}
	return writeNew(filepath.Join(dest, m.Target+".json"), data)
}

func sign(name, key string) error {
	data, e := os.ReadFile(name)
	if e != nil {
		return e
	}
	var m update.Manifest
	if json.Unmarshal(data, &m) != nil || update.Version(m.Version) < 0 || !platform.MatchString(m.Target) || filepath.Base(name) != m.Target+".json" || len(m.SHA256) != 64 || m.Signatures == nil || m.Size > update.MaxBytes {
		return update.ErrInvalid
	}
	if _, e = hex.DecodeString(m.SHA256); e != nil {
		return e
	}
	f, e := os.Open(filepath.Join(filepath.Dir(name), m.SHA256+".zip"))
	if e != nil {
		return e
	}
	defer f.Close()
	hash := sha256.New()
	n, e := io.Copy(hash, io.LimitReader(f, update.MaxBytes+1))
	if e != nil || n != m.Size || hex.EncodeToString(hash.Sum(nil)) != m.SHA256 {
		return update.ErrInvalid
	}
	bytes, e := os.ReadFile(key)
	if e != nil || len(bytes) != ed25519.SeedSize {
		return update.ErrInvalid
	}
	defer clear(bytes)
	k := ed25519.NewKeyFromSeed(bytes)
	defer clear(k)
	m.Signatures[hex.EncodeToString(k.Public().(ed25519.PublicKey))] = hex.EncodeToString(ed25519.Sign(k, m.Payload()))
	update.Target = m.Target
	if !m.Verified() {
		return update.ErrInvalid
	}
	data, e = json.Marshal(m)
	if e != nil {
		return e
	}
	if e = writeNew(name+".new", data); e != nil {
		return e
	}
	return os.Rename(name+".new", name)
}

var asset = regexp.MustCompile(`^[0-9a-f]{64}\.zip$`)

func serve(dir, listen string) error {
	root, e := os.OpenRoot(dir)
	if e != nil {
		return e
	}
	defer root.Close()
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name, ok := strings.CutPrefix(r.URL.Path, update.Path)
		if r.Method != "GET" || !ok || !asset.MatchString(name) {
			http.NotFound(w, r)
			return
		}
		f, e := root.Open(name)
		if e != nil {
			http.NotFound(w, r)
			return
		}
		defer f.Close()
		info, e := f.Stat()
		if e != nil || !info.Mode().IsRegular() {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Length", strconv.FormatInt(info.Size(), 10))
		io.Copy(w, f)
	})
	srv := http.Server{Addr: listen, Handler: handler, ReadHeaderTimeout: 5 * time.Second, WriteTimeout: 5 * time.Minute, IdleTimeout: 10 * time.Second}
	return srv.ListenAndServe()
}

func command(args []string) error {
	if len(args) == 2 && args[0] == "keygen" {
		pub, key, e := ed25519.GenerateKey(rand.Reader)
		if e != nil {
			return e
		}
		defer clear(key)
		if e = writeNew(args[1], key.Seed()); e != nil {
			return e
		}
		fmt.Println(hex.EncodeToString(pub))
		return nil
	}
	if (len(args) == 4 || len(args) == 5) && args[0] == "pack" {
		if len(args) == 5 {
			update.Target = args[4]
		}
		return pack(args[1], args[2], args[3])
	}
	if len(args) == 3 && args[0] == "sign" {
		return sign(args[1], args[2])
	}
	if len(args) == 3 && args[0] == "serve" {
		return serve(args[1], args[2])
	}
	return errors.New("keygen NEW-KEY | pack CLEAN-DIR OUTPUT VERSION [TARGET] | sign MANIFEST KEY | serve PUBLIC-DIR IP:PORT")
}
func main() {
	if e := command(os.Args[1:]); e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
