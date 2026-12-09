// Package core holds the platform-independent rules: discovery, assessment,
// backup and the transactional apply.
package core

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type Install struct {
	Root         string `json:"root"`
	Executable   string `json:"executable"`
	Version      string `json:"version"`
	Build        string `json:"build"`
	Architecture string `json:"architecture"`
	// Kind separates the desktop client from Antigravity IDE, a VS Code fork
	// that has no language server and cannot be patched by this tool.
	Kind       string   `json:"kind"`
	Components []string `json:"components"`
}

const (
	KindDesktop = "desktop"
	KindIDE     = "ide"
)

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
			exe, kind := findAntigravityExe(dir)
			key := strings.ToLower(filepath.Clean(dir))
			if exe == "" || seen[key] {
				continue
			}
			seen[key] = true
			found = append(found, inspect(dir, exe, kind))
		}
	}
	// The desktop client comes first: on a machine with both products the IDE
	// sorts earlier alphabetically and used to shadow the one that can be patched.
	sort.Slice(found, func(i, j int) bool {
		if found[i].Kind != found[j].Kind {
			return found[i].Kind == KindDesktop
		}
		return found[i].Root < found[j].Root
	})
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
func findAntigravityExe(dir string) (string, string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", ""
	}
	ide := ""
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := strings.ToLower(entry.Name())
		switch name {
		case "antigravity.exe":
			return filepath.Join(dir, entry.Name()), KindDesktop
		case "antigravity ide.exe":
			ide = filepath.Join(dir, entry.Name())
		}
	}
	if ide != "" {
		return ide, KindIDE
	}
	return "", ""
}

func inspect(root, exe, kind string) Install {
	version, build := detectVersion(root)
	install := Install{Root: root, Executable: exe, Version: version, Build: build,
		Kind: kind, Architecture: PEMachine(exe)}
	install.Components = components(root)
	return install
}

// humanSize keeps a file size readable in a sentence.
func humanSize(size int64) string {
	const mb = 1 << 20
	if size >= mb {
		return fmt.Sprintf("%.1f МБ", float64(size)/mb)
	}
	if size >= 1024 {
		return fmt.Sprintf("%.1f КБ", float64(size)/1024)
	}
	return fmt.Sprintf("%d Б", size)
}

// shortHash shows enough of a checksum to compare screenshots without pasting
// sixty-four characters into a chat.
func shortHash(hash string) string {
	if len(hash) > 12 {
		return hash[:12] + "…"
	}
	return hash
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

// ErrUnsupportedProduct marks the IDE, which is a different application.
var ErrUnsupportedProduct = errors.New("Antigravity IDE is not supported")

// ErrIntegrity marks a mismatch between the files and any profile.
var ErrIntegrity = errors.New("the installation does not match the profile")

// DiscoverOne inspects a known installation directory.
func DiscoverOne(root, exe string) Install {
	kind := KindDesktop
	if strings.EqualFold(filepath.Base(exe), "antigravity ide.exe") {
		kind = KindIDE
	}
	return inspect(root, exe, kind)
}

// Describe turns a technical failure into something a person can act on.
func Describe(err error) string {
	var absent *LiteralAbsentError
	if errors.As(err, &absent) {
		return fmt.Sprintf(
			"В этой сборке Antigravity нет проверки, которую правит патч: Google убрал её или перенёс в другое место. Файл %s (%s, SHA-256 %s) не содержит «%s», поэтому менять нечего. Патч к этой сборке неприменим — пришлите отчёт, по нему видно, что изменилось.",
			absent.Target, humanSize(absent.Size), shortHash(absent.SHA256), absent.Literal)
	}
	switch {
	case errors.Is(err, ErrAlreadyPatched):
		return "Патч уже применён: в файле стоит наша замена, а исходной строки нет. Нажмите «Вернуть оригинал», затем пропатчьте заново."
	case errors.Is(err, ErrUnsupportedProduct):
		return "Это Antigravity IDE — отдельный продукт на базе VS Code. Патч для него не предназначен: в нём нет файла, который правит эта программа. Установите Antigravity с сайта Google."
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
	State   string             `json:"state"`
	Profile string             `json:"profile,omitempty"`
	Targets []TargetInspection `json:"targets"`
	Reasons []string           `json:"reasons"`
}

const (
	StateNoProfile        = "noProfile"
	StateAvailable        = "available"
	StateApplied          = "applied"
	StatePartial          = "partial"
	StateIntegrityFailure = "integrityMismatch"
)
