package core

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type Entry struct {
	Path   string `json:"path"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

type Manifest struct {
	ID        string    `json:"id"`
	CreatedAt time.Time `json:"createdAt"`
	Version   string    `json:"version"`
	Build     string    `json:"build"`
	Root      string    `json:"root"`
	Entries   []Entry   `json:"entries"`
}

type Store struct{ Root string }

func (s Store) dir(id string) string { return filepath.Join(s.Root, id) }

func (s Store) payload(id string) string { return filepath.Join(s.dir(id), "original") }

// Create copies the installation and proves the copy matches the source.
func (s Store) Create(install Install) (Manifest, error) {
	if err := os.MkdirAll(s.Root, 0o700); err != nil {
		return Manifest{}, err
	}
	id := SHA256Bytes([]byte(install.Root + "|" + install.Version + "|" + install.Build))
	if _, err := s.Verify(id); err == nil {
		return s.readManifest(id)
	}
	stage := filepath.Join(s.Root, ".stage-"+id)
	_ = os.RemoveAll(stage)
	if err := os.MkdirAll(stage, 0o700); err != nil {
		return Manifest{}, err
	}
	defer os.RemoveAll(stage)
	if err := CopyTree(install.Root, filepath.Join(stage, "original")); err != nil {
		return Manifest{}, fmt.Errorf("copy bundle: %w", err)
	}
	entries, err := Inventory(filepath.Join(stage, "original"))
	if err != nil {
		return Manifest{}, err
	}
	source, err := Inventory(install.Root)
	if err != nil {
		return Manifest{}, err
	}
	if !equalEntries(entries, source) {
		return Manifest{}, errors.New("the source changed while the backup was being taken")
	}
	manifest := Manifest{ID: id, CreatedAt: time.Now().UTC(), Version: install.Version,
		Build: install.Build, Root: install.Root, Entries: entries}
	data, err := json.MarshalIndent(manifest, "", "  ")
	if err != nil {
		return Manifest{}, err
	}
	if err := os.WriteFile(filepath.Join(stage, "manifest.json"), data, 0o600); err != nil {
		return Manifest{}, err
	}
	if err := os.Rename(stage, s.dir(id)); err != nil {
		return Manifest{}, err
	}
	return manifest, nil
}

func (s Store) readManifest(id string) (Manifest, error) {
	data, err := os.ReadFile(filepath.Join(s.dir(id), "manifest.json"))
	if err != nil {
		return Manifest{}, err
	}
	var manifest Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		return Manifest{}, err
	}
	if manifest.ID != id {
		return Manifest{}, errors.New("manifest identifier mismatch")
	}
	return manifest, nil
}

// Verify re-reads a backup and compares it with its manifest.
func (s Store) Verify(id string) (Manifest, error) {
	if len(id) != 64 {
		return Manifest{}, errors.New("invalid backup identifier")
	}
	manifest, err := s.readManifest(id)
	if err != nil {
		return Manifest{}, err
	}
	entries, err := Inventory(s.payload(id))
	if err != nil {
		return Manifest{}, err
	}
	if !equalEntries(entries, manifest.Entries) {
		return Manifest{}, errors.New("backup inventory or checksum mismatch")
	}
	return manifest, nil
}

// Restore replaces the installation with the backup, atomically where possible.
func (s Store) Restore(id string, install Install, env Env, requireOriginal bool) (bool, error) {
	manifest, err := s.Verify(id)
	if err != nil {
		return false, err
	}
	if manifest.Root != install.Root {
		return false, errors.New("this backup belongs to another installation")
	}
	if requireOriginal {
		// A backup is only an "original" if the executable inside it still
		// carries the vendor's Authenticode signature. Without this check a copy
		// taken after a patch silently restores the patched client, and the
		// panel then reports "patched" with no way forward.
		exe := filepath.Join(s.payload(id), filepath.Base(install.Executable))
		signature, err := env.VerifySignature(exe)
		if err != nil {
			return false, fmt.Errorf("cannot check the backup signature: %w", err)
		}
		if signature.Status != "originalGoogle" {
			return false, errors.New("the backup was taken from an already modified client, so it cannot restore the original")
		}
	}
	stage := filepath.Join(filepath.Dir(install.Root), ".gravity-restore-"+id[:8])
	_ = os.RemoveAll(stage)
	if err := CopyTree(s.payload(id), stage); err != nil {
		return false, err
	}
	defer os.RemoveAll(stage)
	entries, err := Inventory(stage)
	if err != nil {
		return false, err
	}
	if !equalEntries(entries, manifest.Entries) {
		return false, errors.New("the restored copy does not match the backup")
	}
	if err := env.ReplaceBundle(install.Root, stage); err != nil {
		return false, err
	}
	return true, nil
}

func Inventory(root string) ([]Entry, error) {
	var entries []Entry
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		hash, err := SHA256File(path)
		if err != nil {
			return err
		}
		entries = append(entries, Entry{Path: filepath.ToSlash(rel), SHA256: hash, Size: info.Size()})
		return nil
	})
	if err != nil {
		return nil, err
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Path < entries[j].Path })
	return entries, nil
}

func equalEntries(a, b []Entry) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// CopyTree copies a directory tree, preserving file contents. Symbolic links are
// refused: a bundle must not reach outside itself.
func CopyTree(src, dst string) error {
	return filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		if strings.HasPrefix(rel, "..") {
			return errors.New("path escapes the bundle")
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		if d.Type()&fs.ModeSymlink != 0 {
			return errors.New("symbolic links are not supported inside a bundle")
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		in, err := os.Open(path)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, info.Mode().Perm())
		if err != nil {
			return err
		}
		if _, err := io.Copy(out, in); err != nil {
			out.Close()
			return err
		}
		return out.Close()
	})
}
