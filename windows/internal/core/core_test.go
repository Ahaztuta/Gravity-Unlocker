package core

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"gravityunlocker/internal/profile"
)

const fixture = "gate=ineligible;proxy=https_proxy;\n"

type fakeEnv struct {
	quitCalls   int
	launchCalls int
	locked      bool
	failLock    bool
	failReplace bool
	signature   string
}

func (f *fakeEnv) QuitApp(Install) error   { f.quitCalls++; return nil }
func (f *fakeEnv) LaunchApp(Install) error { f.launchCalls++; return nil }
func (f *fakeEnv) Lock(Install) (func(), error) {
	if f.failLock || f.locked {
		return nil, os.ErrPermission
	}
	f.locked = true
	return func() { f.locked = false }, nil
}
func (f *fakeEnv) VerifySignature(string) (Signature, error) {
	status := f.signature
	if status == "" {
		// A pristine fixture carries the vendor signature; tests that need a
		// modified client set this explicitly.
		status = "originalGoogle"
	}
	return Signature{Status: status}, nil
}
func (f *fakeEnv) ReplaceBundle(current, staged string) error {
	if f.failReplace {
		return os.ErrPermission
	}
	old := current + ".old"
	_ = os.RemoveAll(old)
	if err := os.Rename(current, old); err != nil {
		return err
	}
	if err := os.Rename(staged, current); err != nil {
		_ = os.Rename(old, current)
		return err
	}
	return os.RemoveAll(old)
}

func makeInstall(t *testing.T) Install {
	t.Helper()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "resources", "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "resources", "app"), 0o755); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(root, "resources", "bin", "language_server.exe")
	if err := os.WriteFile(target, []byte(fixture), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "resources", "app", "package.json"),
		[]byte(`{"version":"2.37.0"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "Antigravity.exe"), peStub(), 0o755); err != nil {
		t.Fatal(err)
	}
	return inspect(root, filepath.Join(root, "Antigravity.exe"), KindDesktop)
}

// peStub is a minimal PE image header declaring amd64.
func peStub() []byte {
	header := make([]byte, 0x100)
	header[0], header[1] = 'M', 'Z'
	header[0x3c] = 0x40
	copy(header[0x40:], []byte{'P', 'E', 0, 0, 0x64, 0x86})
	return header
}

func makeProfile(t *testing.T, install Install) profile.Profile {
	t.Helper()
	target := filepath.Join(install.Root, "resources", "bin", "language_server.exe")
	original, err := SHA256File(target)
	if err != nil {
		t.Fatal(err)
	}
	patched := []byte("gate=inexigible;proxy=AG_LS_PROXY;\n")
	one := 1
	return profile.Profile{
		SchemaVersion: profile.SchemaVersion, ID: "fixture-profile", DisplayName: "Fixture",
		AppType: "desktop", ClientVersion: install.Version, ClientBuild: install.Build,
		Architectures: []string{"amd64", "arm64"}, AllowedOperations: []string{"replaceEqualLength"},
		Conditions: profile.Conditions{}, Backup: profile.BackupRule{Required: true, Scope: "bundle"},
		Verification: profile.VerificationRule{RecomputeHashes: true, ExpectedSignature: "any"},
		Rollback:     profile.RollbackRule{Strategy: "restoreBackup"},
		TestStatus:   profile.TestStatus{State: "synthetic"},
		Targets: []profile.Target{{
			Path: "resources/bin/language_server.exe", OriginalSHA256: original,
			ExpectedSHA256: SHA256Bytes(patched),
			Operations: []profile.Operation{
				{Op: "replaceEqualLength", From: "ineligible", To: "inexigible", Occurrences: &one},
				{Op: "replaceEqualLength", From: "https_proxy", To: "AG_LS_PROXY", Occurrences: &one},
			},
		}},
	}
}

func TestDiscoverFindsInstall(t *testing.T) {
	install := makeInstall(t)
	_ = os.WriteFile(install.Executable, []byte("MZ"), 0o755)
	found, err := Discover([]string{filepath.Dir(install.Root)})
	if err != nil {
		t.Fatal(err)
	}
	if len(found) != 1 || found[0].Version != "2.37.0" {
		t.Fatalf("unexpected discovery: %+v", found)
	}
}

func TestAssessStates(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	if got := Assess(install, []profile.Profile{p}).State; got != StateAvailable {
		t.Fatalf("expected available, got %s", got)
	}
	target := filepath.Join(install.Root, "resources", "bin", "language_server.exe")
	if err := os.WriteFile(target, []byte("gate=inexigible;proxy=AG_LS_PROXY;\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := Assess(install, []profile.Profile{p}).State; got != StateApplied {
		t.Fatalf("expected applied, got %s", got)
	}
	if err := os.WriteFile(target, []byte("different\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := Assess(install, []profile.Profile{p}).State; got != StateIntegrityFailure {
		t.Fatalf("expected mismatch, got %s", got)
	}
	if got := Assess(install, nil).State; got != StateNoProfile {
		t.Fatalf("expected no profile, got %s", got)
	}
}

func TestDryRunChangesNothing(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	store := Store{Root: t.TempDir()}
	env := &fakeEnv{}
	report, err := Apply(install, []profile.Profile{p}, store, env, Options{DryRun: true})
	if err != nil {
		t.Fatal(err)
	}
	if report.Applied {
		t.Fatal("dry run must not apply")
	}
	if env.quitCalls != 0 {
		t.Fatal("dry run must not quit the client")
	}
	data, _ := os.ReadFile(filepath.Join(install.Root, "resources", "bin", "language_server.exe"))
	if string(data) != fixture {
		t.Fatal("dry run changed the files")
	}
}

func TestApplyAndBackup(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	store := Store{Root: t.TempDir()}
	env := &fakeEnv{}
	report, err := Apply(install, []profile.Profile{p}, store, env, Options{Confirmed: true})
	if err != nil {
		t.Fatal(err)
	}
	if !report.Applied || report.BackupID == "" {
		t.Fatalf("unexpected report: %+v", report)
	}
	data, _ := os.ReadFile(filepath.Join(install.Root, "resources", "bin", "language_server.exe"))
	if string(data) != "gate=inexigible;proxy=AG_LS_PROXY;\n" {
		t.Fatalf("patched bytes wrong: %q", data)
	}
	if env.quitCalls != 1 || env.launchCalls != 1 {
		t.Fatalf("expected quit and launch, got %d/%d", env.quitCalls, env.launchCalls)
	}
	if _, err := store.Verify(report.BackupID); err != nil {
		t.Fatalf("backup verification failed: %v", err)
	}
	backup := filepath.Join(store.Root, report.BackupID, "original", "resources", "bin", "language_server.exe")
	original, err := os.ReadFile(backup)
	if err != nil || string(original) != fixture {
		t.Fatalf("backup does not hold the original: %v", err)
	}
	if report.StateAfter != StateApplied {
		t.Fatalf("unexpected state %s", report.StateAfter)
	}
}

func TestApplyIsIdempotent(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	store := Store{Root: t.TempDir()}
	if _, err := Apply(install, []profile.Profile{p}, store, &fakeEnv{}, Options{Confirmed: true}); err != nil {
		t.Fatal(err)
	}
	second, err := Apply(install, []profile.Profile{p}, store, &fakeEnv{}, Options{Confirmed: true})
	if err != nil {
		t.Fatal(err)
	}
	if !second.AlreadyApplied || second.Applied {
		t.Fatalf("second apply must be a no-op: %+v", second)
	}
}

func TestApplyRequiresConfirmation(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	if _, err := Apply(install, []profile.Profile{p}, Store{Root: t.TempDir()}, &fakeEnv{}, Options{}); err == nil {
		t.Fatal("expected confirmation error")
	}
}

func TestApplyRefusesIntegrityMismatch(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	target := filepath.Join(install.Root, "resources", "bin", "language_server.exe")
	if err := os.WriteFile(target, []byte("something else\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := Apply(install, []profile.Profile{p}, Store{Root: t.TempDir()}, &fakeEnv{}, Options{Confirmed: true}); err == nil {
		t.Fatal("expected integrity error")
	}
}

func TestApplyRefusesWhenLocked(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	env := &fakeEnv{failLock: true}
	if _, err := Apply(install, []profile.Profile{p}, Store{Root: t.TempDir()}, env, Options{Confirmed: true}); err == nil {
		t.Fatal("expected lock error")
	}
}

func TestRestoreReturnsOriginal(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	store := Store{Root: t.TempDir()}
	// A real original carries the vendor signature; the fake environment has to
	// say so, otherwise the new guard (rightly) refuses to call it an original.
	env := &fakeEnv{signature: "originalGoogle"}
	report, err := Apply(install, []profile.Profile{p}, store, env, Options{Confirmed: true})
	if err != nil {
		t.Fatal(err)
	}
	changed, err := store.Restore(report.BackupID, install, env, true)
	if err != nil {
		t.Fatal(err)
	}
	if !changed {
		t.Fatal("restore reported no change")
	}
	data, _ := os.ReadFile(filepath.Join(install.Root, "resources", "bin", "language_server.exe"))
	if string(data) != fixture {
		t.Fatalf("restore did not return the original: %q", data)
	}
}

func TestRestoreRefusesBackupFromModifiedClient(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	store := Store{Root: t.TempDir()}
	env := &fakeEnv{signature: "originalGoogle"}
	report, err := Apply(install, []profile.Profile{p}, store, env, Options{Confirmed: true})
	if err != nil {
		t.Fatal(err)
	}
	// After the patch the client is no longer the vendor's: restoring must not
	// treat the copy as something it can verify against a Google signature.
	env.signature = "local"
	if _, err := store.Restore(report.BackupID, install, env, true); err == nil {
		t.Fatal("expected restore to refuse a backup of a modified client")
	}
}

func TestCorruptedBackupIsDetected(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	store := Store{Root: t.TempDir()}
	report, err := Apply(install, []profile.Profile{p}, store, &fakeEnv{}, Options{Confirmed: true})
	if err != nil {
		t.Fatal(err)
	}
	payload := filepath.Join(store.Root, report.BackupID, "original", "resources", "bin", "language_server.exe")
	if err := os.WriteFile(payload, []byte("corrupted"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Verify(report.BackupID); err == nil {
		t.Fatal("corrupted backup was accepted")
	}
}

func TestPEMachine(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "a.exe")
	header := make([]byte, 0x100)
	header[0], header[1] = 'M', 'Z'
	header[0x3c] = 0x40
	copy(header[0x40:], []byte{'P', 'E', 0, 0, 0x64, 0x86})
	if err := os.WriteFile(path, header, 0o644); err != nil {
		t.Fatal(err)
	}
	if got := PEMachine(path); got != "amd64" {
		t.Fatalf("expected amd64, got %q", got)
	}
}

func TestDiscoverSkipsSwapLeftovers(t *testing.T) {
	install := makeInstall(t)
	leftover := install.Root + ".gravity-old"
	if err := CopyTree(install.Root, leftover); err != nil {
		t.Fatal(err)
	}
	found, err := Discover([]string{filepath.Dir(install.Root)})
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range found {
		if strings.Contains(item.Root, ".gravity-old") {
			t.Fatalf("a leftover swap directory was discovered as an installation: %s", item.Root)
		}
	}
}

func TestLockIsReclaimedAfterStaleTimeout(t *testing.T) {
	dir := t.TempDir()
	key := "abc"
	// An abandoned lock: created long ago, never refreshed.
	path := filepath.Join(dir, key+".lock")
	if err := os.Mkdir(path, 0o700); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-5 * time.Minute)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
	unlock, err := AcquireLock(dir, key, 90*time.Second)
	if err != nil {
		t.Fatalf("a stale lock must be reclaimed, got %v", err)
	}
	unlock()
}

func TestLockBlocksWhileAlive(t *testing.T) {
	dir := t.TempDir()
	key := "live"
	unlock, err := AcquireLock(dir, key, 90*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := AcquireLock(dir, key, 90*time.Second); err == nil {
		t.Fatal("a live lock must refuse a second operation")
	}
	unlock()
	again, err := AcquireLock(dir, key, 90*time.Second)
	if err != nil {
		t.Fatalf("the lock was not released: %v", err)
	}
	again()
}

func TestApplyRebuildsProfileForOriginalClient(t *testing.T) {
	install := makeInstall(t)
	good := makeProfile(t, install)
	// A profile that describes a different binary of the same version.
	stale := good
	stale.Targets = append([]profile.Target{}, good.Targets...)
	stale.Targets[0].OriginalSHA256 = strings.Repeat("a", 64)
	env := &fakeEnv{signature: "originalGoogle"}

	report, err := Apply(install, []profile.Profile{stale}, Store{Root: t.TempDir()}, env, Options{Confirmed: true})
	if err != nil {
		t.Fatalf("a vendor-signed client must be repaired, not rejected: %v", err)
	}
	if !report.Applied {
		t.Fatal("the patch was not applied")
	}
}

func TestApplyRejectsStaleProfileForModifiedClient(t *testing.T) {
	install := makeInstall(t)
	good := makeProfile(t, install)
	stale := good
	stale.Targets = append([]profile.Target{}, good.Targets...)
	stale.Targets[0].OriginalSHA256 = strings.Repeat("a", 64)
	env := &fakeEnv{signature: "local"}

	if _, err := Apply(install, []profile.Profile{stale}, Store{Root: t.TempDir()}, env, Options{Confirmed: true}); err == nil {
		t.Fatal("a client that is no longer vendor-signed must not be repaired automatically")
	}
}

func TestApplyRefusesBackupForModifiedClient(t *testing.T) {
	install := makeInstall(t)
	p := makeProfile(t, install)
	env := &fakeEnv{signature: "local"}
	if _, err := Apply(install, []profile.Profile{p}, Store{Root: t.TempDir()}, env, Options{Confirmed: true}); err == nil {
		t.Fatal("expected the backup to be refused for a modified client")
	}
}
