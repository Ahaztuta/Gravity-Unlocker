// Package core holds the platform-independent rules: discovery, assessment,
// backup and the transactional apply.
package core

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type Install struct {
	Root         string   `json:"root"`
	Executable   string   `json:"executable"`
	Version      string   `json:"version"`
	Build        string   `json:"build"`
	Architecture string   `json:"architecture"`
	Components   []string `json:"components"`
}

func SHA256File(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func SHA256Bytes(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// PEMachine returns the architecture of a Windows executable, or "" if the file
// is not a PE image.
func PEMachine(path string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	header := make([]byte, 0x40)
	if _, err := io.ReadFull(f, header); err != nil {
		return ""
	}
	if header[0] != 'M' || header[1] != 'Z' {
		return ""
	}
	offset := int64(binary.LittleEndian.Uint32(header[0x3c:]))
	if offset <= 0 || offset > 1<<20 {
		return ""
	}
	sig := make([]byte, 6)
	if _, err := f.ReadAt(sig, offset); err != nil {
		return ""
	}
	if sig[0] != 'P' || sig[1] != 'E' || sig[2] != 0 || sig[3] != 0 {
		return ""
	}
	switch binary.LittleEndian.Uint16(sig[4:]) {
	case 0x8664:
		return "amd64"
	case 0xaa64:
		return "arm64"
	case 0x14c:
		return "386"
	default:
		return ""
	}
}

// Discover finds Antigravity installations under the given roots. It looks one
// level deep because Windows installs are usually <root>\<Product>\App.exe.
func Discover(roots []string) ([]Install, error) {
	var found []Install
	seen := map[string]bool{}
	for _, root := range roots {
		candidates := []string{root}
		if entries, err := os.ReadDir(root); err == nil {
			for _, entry := range entries {
				if entry.IsDir() && !isSwapLeftover(entry.Name()) {
					candidates = append(candidates, filepath.Join(root, entry.Name()))
				}
			}
		}
		for _, dir := range candidates {
			exe := findAntigravityExe(dir)
			key := strings.ToLower(filepath.Clean(dir))
			if exe == "" || seen[key] {
				continue
			}
			seen[key] = true
			found = append(found, inspect(dir, exe))
		}
	}
	sort.Slice(found, func(i, j int) bool { return found[i].Root < found[j].Root })
	return found, nil
}

// isSwapLeftover reports whether a directory is a temporary copy this tool
// created while swapping bundles. Such a copy contains a full installation and
// would otherwise be discovered as a second Antigravity.
func isSwapLeftover(name string) bool {
	lower := strings.ToLower(name)
	return strings.HasSuffix(lower, ".gravity-old") ||
		strings.HasPrefix(lower, ".gravity-restore-") ||
		strings.HasPrefix(lower, ".gravity-stage-")
}

// findAntigravityExe matches the executable case-insensitively, because Windows
// path casing is not stable between installers.
func findAntigravityExe(dir string) string {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := strings.ToLower(entry.Name())
		if name == "antigravity.exe" || name == "antigravity ide.exe" {
			return filepath.Join(dir, entry.Name())
		}
	}
	return ""
}

func inspect(root, exe string) Install {
	version, build := "unknown", "unknown"
	if data, err := os.ReadFile(filepath.Join(root, "resources", "app", "package.json")); err == nil {
		var pkg struct {
			Version string `json:"version"`
		}
		if json.Unmarshal(data, &pkg) == nil && pkg.Version != "" {
			version, build = pkg.Version, pkg.Version
		}
	}
	install := Install{Root: root, Executable: exe, Version: version, Build: build,
		Architecture: PEMachine(exe)}
	install.Components = components(root)
	return install
}

// components lists the executables a profile is likely to target.
func components(root string) []string {
	var out []string
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}
		if !strings.EqualFold(filepath.Ext(path), ".exe") {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return nil
		}
		out = append(out, filepath.ToSlash(rel))
		return nil
	})
	sort.Strings(out)
	return out
}

var ErrNoProfile = errors.New("no compatible profile for this build")

// ErrIntegrity marks a mismatch between the files and any profile.
var ErrIntegrity = errors.New("the installation does not match the profile")

// DiscoverOne inspects a known installation directory.
func DiscoverOne(root, exe string) Install { return inspect(root, exe) }

// Describe turns a technical failure into something a person can act on.
func Describe(err error) string {
	switch {
	case errors.Is(err, ErrNoProfile):
		return "Для этой версии Antigravity нет подходящего патча: нажмите «Подготовить патч для этой версии»."
	case strings.Contains(err.Error(), "backup refused"):
		return "Клиент уже изменён, поэтому копию оригинала снять нельзя. Верните оригинал или переустановите Antigravity."
	case errors.Is(err, ErrIntegrity):
		return "Файлы Antigravity не совпадают с патчем. Скорее всего, клиент обновился или уже был изменён. Верните оригинал и повторите."
	case errors.Is(err, ErrConfirmationRequired):
		return "Применение требует подтверждения: добавьте --yes."
	case errors.Is(err, os.ErrPermission):
		return "Windows не разрешила изменить папку приложения. Запустите программу от имени администратора."
	default:
		text := err.Error()
		if strings.Contains(text, "another operation") {
			return "С этой установкой уже работает другая операция. Дождитесь её завершения."
		}
		if strings.Contains(text, "no space") {
			return "Недостаточно свободного места для копии."
		}
		return text
	}
}

type TargetInspection struct {
	Path            string `json:"path"`
	Exists          bool   `json:"exists"`
	SHA256          string `json:"sha256,omitempty"`
	MatchesOriginal bool   `json:"matchesOriginal"`
	MatchesExpected bool   `json:"matchesExpected"`
}

type Assessment struct {
	State    string             `json:"state"`
	Profile  string             `json:"profile,omitempty"`
	Targets  []TargetInspection `json:"targets"`
	Reasons  []string           `json:"reasons"`
}

const (
	StateNoProfile        = "noProfile"
	StateAvailable        = "available"
	StateApplied          = "applied"
	StatePartial          = "partial"
	StateIntegrityFailure = "integrityMismatch"
)
