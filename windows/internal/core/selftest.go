package core

import (
	"os"
	"path/filepath"
	"runtime"
	"sort"

	"gravityunlocker/internal/profile"
)

// SelfTest is what the user can send when something does not work.
type SelfTest struct {
	Version       string             `json:"version"`
	OS            string             `json:"os"`
	Arch          string             `json:"arch"`
	Roots         []string           `json:"roots"`
	Installations []Install          `json:"installations"`
	Profiles      int                `json:"profiles"`
	Rejected      []profile.Rejected `json:"rejected"`
	BackupsDir    string             `json:"backupsDirectory"`
	Writable      map[string]bool    `json:"writable"`
	Problems      []string           `json:"problems"`
}

// RunSelfTest inspects the machine without changing anything.
func RunSelfTest(version string, roots []string, profiles []profile.Profile,
	rejected []profile.Rejected, backups string) SelfTest {
	result := SelfTest{Version: version, OS: runtime.GOOS, Arch: runtime.GOARCH,
		Roots: roots, Profiles: len(profiles), Rejected: rejected, BackupsDir: backups,
		Writable: map[string]bool{}}

	found, _ := Discover(roots)
	result.Installations = found
	if len(found) == 0 {
		result.Problems = append(result.Problems,
			"Antigravity не найден в стандартных папках. Укажите путь вручную: gravity status --app PATH")
	}
	for _, install := range found {
		if install.Version == "unknown" {
			result.Problems = append(result.Problems,
				"Не удалось прочитать версию Antigravity в "+install.Root)
		}
		if install.Architecture == "" {
			result.Problems = append(result.Problems,
				"Не удалось определить архитектуру "+install.Executable)
		}
	}
	if len(profiles) == 0 {
		result.Problems = append(result.Problems,
			"Нет ни одного профиля. Создайте его: gravity profile derive --app PATH")
	}
	for _, dir := range append([]string{backups}, roots...) {
		if dir == "" {
			continue
		}
		probe := dir
		if _, err := os.Stat(probe); err != nil {
			probe = filepath.Dir(probe)
		}
		result.Writable[dir] = isWritable(probe)
	}
	return result
}

func isWritable(dir string) bool {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return false
	}
	probe := filepath.Join(dir, ".gravity-write-test")
	if err := os.WriteFile(probe, []byte("x"), 0o600); err != nil {
		return false
	}
	_ = os.Remove(probe)
	return true
}

// SortedProblems returns a stable order for display.
func (s SelfTest) SortedProblems() []string {
	out := append([]string(nil), s.Problems...)
	sort.Strings(out)
	return out
}
