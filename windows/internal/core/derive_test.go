package core

import (
	"os"
	"path/filepath"
	"testing"

	"gravityunlocker/internal/profile"
)

func TestDeriveBuildsApplicableProfile(t *testing.T) {
	install := makeInstall(t)
	derived, err := Derive(install, DeriveOptions{Literal: "ineligible", Replacement: "inexigible"})
	if err != nil {
		t.Fatal(err)
	}
	if derived.Occurrences != 1 {
		t.Fatalf("expected one occurrence, got %d", derived.Occurrences)
	}
	if issues := derived.Profile.Validate(); len(issues) > 0 {
		t.Fatalf("derived profile is invalid: %+v", issues)
	}
	if derived.Profile.ID == "" || derived.Profile.TestStatus.State != "derived" {
		t.Fatalf("unexpected profile: %+v", derived.Profile)
	}
	// The derived profile must actually match the installation it came from.
	assessment := Assess(install, []profile.Profile{derived.Profile})
	if assessment.State != StateAvailable {
		t.Fatalf("derived profile does not match: %s", assessment.State)
	}
	store := Store{Root: t.TempDir()}
	report, err := Apply(install, []profile.Profile{derived.Profile}, store, &fakeEnv{}, Options{Confirmed: true})
	if err != nil {
		t.Fatal(err)
	}
	if !report.Applied {
		t.Fatal("derived profile was not applied")
	}
}

func TestDeriveRejectsAbsentLiteral(t *testing.T) {
	install := makeInstall(t)
	if _, err := Derive(install, DeriveOptions{Literal: "absent-literal", Replacement: "absent-literal"}); err == nil {
		t.Fatal("expected an error")
	}
}

func TestDeriveRejectsLengthChange(t *testing.T) {
	install := makeInstall(t)
	if _, err := Derive(install, DeriveOptions{Literal: "ineligible", Replacement: "short"}); err == nil {
		t.Fatal("expected an error")
	}
}

func TestSelfTestReportsMissingClient(t *testing.T) {
	empty := t.TempDir()
	report := RunSelfTest("test", []string{empty}, nil, nil, filepath.Join(empty, "Backups"))
	if len(report.Installations) != 0 {
		t.Fatal("unexpected installations")
	}
	found := false
	for _, problem := range report.Problems {
		if problem != "" {
			found = true
		}
	}
	if !found {
		t.Fatal("self test must explain what is missing")
	}
	if _, err := os.Stat(report.BackupsDir); err == nil {
		t.Fatal("self test must not create directories")
	}
}

// Google moves the server binary between builds. A layout we have never seen
// must still produce a profile instead of "cannot read".
func TestDeriveFindsMovedTarget(t *testing.T) {
	install := makeInstall(t)
	stock := filepath.Join(install.Root, "resources", "bin", "language_server.exe")
	moved := filepath.Join(install.Root, "resources", "server", "language_server.exe")
	if err := os.MkdirAll(filepath.Dir(moved), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(stock, moved); err != nil {
		t.Fatal(err)
	}
	install = inspect(install.Root, install.Executable, install.Kind)

	derived, err := Derive(install, DeriveOptions{Literal: "ineligible", Replacement: "inexigible"})
	if err != nil {
		t.Fatal(err)
	}
	if got := derived.Profile.Targets[0].Path; got != "resources/server/language_server.exe" {
		t.Fatalf("derived the wrong target: %s", got)
	}
	if assessment := Assess(install, []profile.Profile{derived.Profile}); assessment.State != StateAvailable {
		t.Fatalf("derived profile does not match the moved layout: %s", assessment.State)
	}
}
