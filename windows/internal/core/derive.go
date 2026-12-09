package core

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"gravityunlocker/internal/patch"
	"gravityunlocker/internal/profile"
)

// ErrAlreadyPatched means the replacement is already in the file: there is
// nothing to derive, because the client carries our own change.
var ErrAlreadyPatched = errors.New("the patched literal is already in place")

// LiteralAbsentError says the file was read but does not contain the string the
// patch replaces. That is not a failure of the tool: the build simply has no
// such check, so there is nothing to change.
type LiteralAbsentError struct {
	Target  string
	Size    int64
	SHA256  string
	Literal string
}

func (e *LiteralAbsentError) Error() string {
	return fmt.Sprintf("literal %q is absent from %s", e.Literal, e.Target)
}

// DeriveOptions describes the single operation a derived profile will contain.
type DeriveOptions struct {
	Literal     string
	Replacement string
	TargetPath  string
	Occurrences *int
}

type Derived struct {
	Profile     profile.Profile `json:"profile"`
	JSON        []byte          `json:"-"`
	Occurrences int             `json:"occurrences"`
	Warnings    []string        `json:"warnings"`
}

// Derive builds a strict profile for the installation in front of it. It only
// reads: nothing is changed until the profile is applied.
func Derive(install Install, opts DeriveOptions) (Derived, error) {
	if opts.Literal == "" || opts.Replacement == "" {
		return Derived{}, errors.New("literal and replacement are required")
	}
	if len(opts.Literal) != len(opts.Replacement) {
		return Derived{}, errors.New("the replacement must preserve length")
	}
	target := opts.TargetPath
	if target == "" {
		target = defaultTarget(install)
	}
	path := filepath.Join(install.Root, filepath.FromSlash(target))
	data, err := os.ReadFile(path)
	if err != nil {
		return Derived{}, fmt.Errorf("cannot read %s inside %s: %w", target, install.Root, err)
	}
	count := patch.CountOccurrences(data, opts.Literal)
	if count == 0 {
		// Two very different situations hide behind "nothing to replace": the
		// client is already patched, or this build never carried the string.
		if patch.CountOccurrences(data, opts.Replacement) > 0 {
			return Derived{}, ErrAlreadyPatched
		}
		return Derived{}, &LiteralAbsentError{
			Target: target, Size: int64(len(data)), SHA256: SHA256Bytes(data), Literal: opts.Literal,
		}
	}
	if opts.Occurrences != nil && count != *opts.Occurrences {
		return Derived{}, fmt.Errorf("literal occurs %d time(s); the rule expects %d", count, *opts.Occurrences)
	}
	patched, err := patch.Apply(data, []profile.Operation{{
		Op: "replaceEqualLength", From: opts.Literal, To: opts.Replacement,
		Occurrences: &count,
	}})
	if err != nil {
		return Derived{}, err
	}
	id := deriveID(install)
	p := profile.Profile{
		SchemaVersion:     profile.SchemaVersion,
		ID:                id,
		DisplayName:       fmt.Sprintf("%s %s %s (derived)", installName(install), install.Version, install.Architecture),
		AppType:           "desktop",
		ClientVersion:     install.Version,
		ClientBuild:       install.Build,
		Architectures:     []string{install.Architecture},
		AllowedOperations: []string{"replaceEqualLength"},
		Conditions: profile.Conditions{
			Notes: "Derived from this installation on demand; not verified by the project.",
		},
		Backup:       profile.BackupRule{Required: true, Scope: "bundle"},
		Verification: profile.VerificationRule{RecomputeHashes: true, ExpectedSignature: "any"},
		Rollback:     profile.RollbackRule{Strategy: "restoreBackup"},
		TestStatus: profile.TestStatus{State: "derived",
			Notes: "Generated locally. Confirm the client starts and works before relying on it."},
		Targets: []profile.Target{{
			Path:           target,
			OriginalSHA256: SHA256Bytes(data),
			ExpectedSHA256: SHA256Bytes(patched),
			Operations: []profile.Operation{{
				Op: "replaceEqualLength", From: opts.Literal, To: opts.Replacement,
				Occurrences: &count,
			}},
		}},
	}
	if issues := p.Validate(); len(issues) > 0 {
		return Derived{}, errors.New(issues[0].Message)
	}
	encoded, err := json.MarshalIndent(p, "", "  ")
	if err != nil {
		return Derived{}, err
	}
	return Derived{Profile: p, JSON: encoded, Occurrences: count}, nil
}

func installName(install Install) string { return "Antigravity" }

// DefaultTargetPath is where the patched string lives in a stock installation.
const DefaultTargetPath = "resources/bin/language_server.exe"

// defaultTarget prefers the stock location but accepts a moved one. Google has
// changed the layout between builds, and a person on a build we have never seen
// should still be able to build a profile instead of reading "cannot read".
func defaultTarget(install Install) string {
	stock := filepath.Join(install.Root, filepath.FromSlash(DefaultTargetPath))
	if info, err := os.Stat(stock); err == nil && !info.IsDir() {
		return DefaultTargetPath
	}
	for _, component := range install.Components {
		if strings.EqualFold(filepath.Base(component), "language_server.exe") {
			return component
		}
	}
	for _, component := range install.Components {
		if strings.Contains(strings.ToLower(filepath.Base(component)), "language_server") {
			return component
		}
	}
	return DefaultTargetPath
}

// deriveID mirrors the macOS naming: kind, version, build, architecture.
func deriveID(install Install) string {
	raw := strings.ToLower(fmt.Sprintf("desktop-%s-%s-%s", install.Version, install.Build, install.Architecture))
	var b strings.Builder
	for _, r := range raw {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			b.WriteRune(r)
		case r == '-' || r == '.' || r == '_' || r == ' ':
			b.WriteRune('-')
		}
	}
	id := strings.Trim(b.String(), "-")
	if len(id) > 64 {
		id = id[:64]
	}
	if id == "" {
		id = "derived-profile"
	}
	return id
}

// SaveProfile writes a derived profile into a catalogue directory.
func SaveProfile(data []byte, dir, id string) (string, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	path := filepath.Join(dir, id+".json")
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return "", err
	}
	return path, nil
}
