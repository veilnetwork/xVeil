package desktopupdate

import (
	"archive/zip"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"runtime"
	"strings"
)

func Entrypoint() string {
	switch strings.SplitN(Target, "-", 2)[0] {
	case "windows":
		return "xveil.exe"
	case "darwin":
		return "xveil.app/Contents/MacOS/xveil"
	default:
		return "xveil"
	}
}

func safeName(s string) bool {
	if len(s) > 1024 || !fs.ValidPath(s) || s == "." || !filepath.IsLocal(s) || strings.ContainsAny(s, "\\:\x00\r\n") {
		return false
	}
	for _, part := range strings.Split(s, "/") {
		if strings.TrimRight(part, ". ") != part {
			return false
		}
	}
	return true
}

func extract(r *zip.Reader, root string) error {
	if len(r.File) == 0 || len(r.File) > 20000 {
		return ErrInvalid
	}
	var size uint64
	seen := map[string]bool{}
	links := map[string]string{}
	for _, entry := range r.File {
		name := strings.TrimSuffix(entry.Name, "/")
		lower := strings.ToLower(name)
		if !safeName(name) || seen[lower] || entry.UncompressedSize64 > MaxUnpacked-size {
			return ErrInvalid
		}
		size += entry.UncompressedSize64
		seen[lower] = true
		dest := filepath.Join(root, filepath.FromSlash(name))
		if entry.FileInfo().IsDir() {
			if e := os.MkdirAll(dest, 0700); e != nil {
				return e
			}
			continue
		}
		if e := os.MkdirAll(filepath.Dir(dest), 0700); e != nil {
			return e
		}
		if strings.HasPrefix(Target, "darwin-") && runtime.GOOS == "darwin" && entry.Mode()&fs.ModeSymlink != 0 {
			// Framework links are created only after all regular file writes.
			data, e := r.Open(name)
			if e != nil {
				return e
			}
			b, e := io.ReadAll(io.LimitReader(data, 1025))
			data.Close()
			rel := string(b)
			if e != nil || len(rel) > 1024 || rel == "" || strings.HasPrefix(rel, "/") || strings.ContainsAny(rel, "\\:\x00") || !strings.HasPrefix(path.Clean(path.Join(path.Dir(name), rel)), "xveil.app/") {
				return ErrInvalid
			}
			links[dest] = rel
			continue
		}
		if !entry.Mode().IsRegular() {
			return ErrInvalid
		}
		stream, e := entry.Open()
		if e != nil {
			return e
		}
		mode := fs.FileMode(0600)
		if entry.Mode()&0111 != 0 || name == Entrypoint() {
			mode = 0700
		}
		file, e := os.OpenFile(dest, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
		if e != nil {
			stream.Close()
			return e
		}
		n, e := io.Copy(file, io.LimitReader(stream, int64(entry.UncompressedSize64)+1))
		streame := stream.Close()
		closee := file.Close()
		if e != nil || streame != nil || closee != nil || uint64(n) != entry.UncompressedSize64 {
			return ErrInvalid
		}
	}
	for dest, rel := range links {
		if e := os.Symlink(rel, dest); e != nil {
			return e
		}
	}
	for dest := range links {
		resolved, e := filepath.EvalSymlinks(dest)
		if e != nil || !strings.HasPrefix(resolved, filepath.Join(root, "xveil.app")+string(os.PathSeparator)) {
			return ErrInvalid
		}
	}
	return nil
}

func CheckTree(root string) error {
	exe := filepath.Join(root, Entrypoint())
	f, e := os.Lstat(exe)
	if e != nil || !f.Mode().IsRegular() || f.Size() == 0 {
		return ErrInvalid
	}
	if strings.HasPrefix(Target, "darwin-") {
		if runtime.GOOS != "darwin" {
			return ErrInvalid
		}
		app := filepath.Join(root, "xveil.app")
		if e := exec.Command("/usr/bin/codesign", "--verify", "--strict", "--deep", "-R", "identifier \"network.veil.xveil\" and anchor apple generic", app).Run(); e != nil {
			return fmt.Errorf("macOS signature: %w", e)
		}
		if e := exec.Command("/usr/sbin/spctl", "--assess", "--type", "execute", app).Run(); e != nil {
			return fmt.Errorf("macOS assessment: %w", e)
		}
	}
	return nil
}

// Stage creates a new directory. No archive entry can name a preexisting
// file. Only a failed temporary extraction is eligible for deletion.
func Stage(parent, archive string) (string, error) {
	r, e := zip.OpenReader(archive)
	if e != nil {
		return "", e
	}
	defer r.Close()
	root, e := os.MkdirTemp(parent, "bundle-")
	if e != nil {
		return "", e
	}
	if e = extract(&r.Reader, root); e == nil {
		e = CheckTree(root)
	}
	if e != nil {
		os.RemoveAll(root)
		return "", e
	}
	return root, nil
}
