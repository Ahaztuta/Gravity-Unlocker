package core

import (
	"encoding/binary"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// writeAsar lays out a minimal archive the way Electron does: a 16-byte
// prefix, a JSON header, then the file contents.
func writeAsar(t *testing.T, path, name string, content []byte) {
	t.Helper()
	header := map[string]any{
		"files": map[string]any{
			name: map[string]any{"size": len(content), "offset": "0"},
		},
	}
	encoded, err := json.Marshal(header)
	if err != nil {
		t.Fatal(err)
	}
	prefix := make([]byte, 16)
	binary.LittleEndian.PutUint32(prefix[0:], 4)
	binary.LittleEndian.PutUint32(prefix[4:], uint32(len(encoded)+8))
	binary.LittleEndian.PutUint32(prefix[8:], uint32(len(encoded)+4))
	binary.LittleEndian.PutUint32(prefix[12:], uint32(len(encoded)))
	blob := append(append(append([]byte{}, prefix...), encoded...), content...)
	if err := os.WriteFile(path, blob, 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestVersionComesFromAsar(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "resources"), 0o755); err != nil {
		t.Fatal(err)
	}
	// No resources/app/package.json: a production build ships only app.asar.
	writeAsar(t, filepath.Join(root, "resources", "app.asar"), "package.json",
		[]byte(`{"name":"antigravity","version":"2.39.0"}`))

	version, build := detectVersion(root)
	if version != "2.39.0" || build != "2.39.0" {
		t.Fatalf("expected 2.39.0 from app.asar, got %q/%q", version, build)
	}
}

func TestVersionFallsBackToUnpackedPackage(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "resources", "app")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "package.json"), []byte(`{"version":"2.37.0"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if version, _ := detectVersion(root); version != "2.37.0" {
		t.Fatalf("expected 2.37.0, got %q", version)
	}
}

func TestVersionSurvivesBrokenAsar(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "resources"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "resources", "app.asar"), []byte("not an archive"), 0o644); err != nil {
		t.Fatal(err)
	}
	if version, _ := detectVersion(root); version != "unknown" {
		t.Fatalf("a broken archive must not invent a version, got %q", version)
	}
}

func TestDiscoverPrefersDesktopOverIDE(t *testing.T) {
	base := t.TempDir()
	// "Antigravity IDE" sorts before "antigravity" in plain string order, which
	// is how the IDE used to become the installation the panel showed.
	ide := filepath.Join(base, "Antigravity IDE")
	desktop := filepath.Join(base, "antigravity")
	for _, dir := range []string{ide, desktop} {
		if err := os.MkdirAll(filepath.Join(dir, "resources", "bin"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(ide, "Antigravity IDE.exe"), peStub(), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(desktop, "Antigravity.exe"), peStub(), 0o755); err != nil {
		t.Fatal(err)
	}

	found, err := Discover([]string{base})
	if err != nil {
		t.Fatal(err)
	}
	if len(found) != 2 {
		t.Fatalf("expected both products, got %d", len(found))
	}
	if found[0].Kind != KindDesktop {
		t.Fatalf("desktop must come first, got %s", found[0].Kind)
	}
	if found[1].Kind != KindIDE {
		t.Fatalf("expected the IDE second, got %s", found[1].Kind)
	}
}

func TestDiagnoseExplainsIDE(t *testing.T) {
	install := Install{Root: `C:\Programs\Antigravity IDE`, Kind: KindIDE, Version: "1.107.0"}
	d := Diagnose(&install, Assessment{State: StateNoProfile}, "unsigned", 0)
	if d.State != "unsupportedProduct" {
		t.Fatalf("expected unsupportedProduct, got %s", d.State)
	}
	if !strings.Contains(d.Explanation, "VS Code") {
		t.Fatalf("explanation should name the product: %q", d.Explanation)
	}
}

func TestDeriveSaysAlreadyPatched(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "resources", "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(root, "resources", "bin", "language_server.exe")
	if err := os.WriteFile(target, []byte("gate=inexigible;\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "Antigravity.exe"), peStub(), 0o755); err != nil {
		t.Fatal(err)
	}
	install := inspect(root, filepath.Join(root, "Antigravity.exe"), KindDesktop)

	_, err := Derive(install, DeriveOptions{Literal: "ineligible", Replacement: "inexigible"})
	if err == nil || !strings.Contains(Describe(err), "Патч уже применён") {
		t.Fatalf("expected an already-patched explanation, got %v", err)
	}
}

func TestDescribeExplainsAbsentLiteral(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "resources", "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "resources", "bin", "language_server.exe"),
		[]byte("nothing to see here\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "Antigravity.exe"), peStub(), 0o755); err != nil {
		t.Fatal(err)
	}
	install := inspect(root, filepath.Join(root, "Antigravity.exe"), KindDesktop)

	_, err := Derive(install, DeriveOptions{Literal: "ineligible", Replacement: "inexigible"})
	if err == nil {
		t.Fatal("expected an error")
	}
	text := Describe(err)
	for _, want := range []string{"нет проверки", "SHA-256", "неприменим"} {
		if !strings.Contains(text, want) {
			t.Fatalf("explanation is missing %q: %s", want, text)
		}
	}
}
