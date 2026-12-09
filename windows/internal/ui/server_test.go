package ui

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"gravityunlocker/internal/core"
	"gravityunlocker/internal/profile"
)

type fakeEnv struct{ signature string }

func (fakeEnv) QuitApp(core.Install) error        { return nil }
func (fakeEnv) LaunchApp(core.Install) error      { return nil }
func (fakeEnv) Lock(core.Install) (func(), error) { return func() {}, nil }
func (f fakeEnv) VerifySignature(string) (core.Signature, error) {
	// The fixture stands in for a pristine client; the derive guard and the
	// backup guard both require the vendor signature.
	if f.signature == "" {
		return core.Signature{Status: "originalGoogle"}, nil
	}
	return core.Signature{Status: f.signature}, nil
}
func (fakeEnv) ReplaceBundle(current, staged string) error {
	if err := os.Rename(current, current+".old"); err != nil {
		return err
	}
	if err := os.Rename(staged, current); err != nil {
		_ = os.Rename(current+".old", current)
		return err
	}
	return os.RemoveAll(current + ".old")
}

const fixtureBody = "gate=ineligible;proxy=https_proxy;\n"

func setup(t *testing.T) (*Server, string) {
	t.Helper()
	base := t.TempDir()
	root := filepath.Join(base, "Antigravity")
	if err := os.MkdirAll(filepath.Join(root, "resources", "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "resources", "app"), 0o755); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(root, "resources", "bin", "language_server.exe")
	if err := os.WriteFile(target, []byte(fixtureBody), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "resources", "app", "package.json"),
		[]byte(`{"version":"2.37.0"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	header := make([]byte, 0x100)
	header[0], header[1] = 'M', 'Z'
	header[0x3c] = 0x40
	copy(header[0x40:], []byte{'P', 'E', 0, 0, 0x64, 0x86})
	if err := os.WriteFile(filepath.Join(root, "Antigravity.exe"), header, 0o755); err != nil {
		t.Fatal(err)
	}

	original, err := core.SHA256File(target)
	if err != nil {
		t.Fatal(err)
	}
	patched := []byte("gate=inexigible;proxy=AG_LS_PROXY;\n")
	one := 1
	p := profile.Profile{
		SchemaVersion: profile.SchemaVersion, ID: "fixture", DisplayName: "Fixture",
		AppType: "desktop", ClientVersion: "2.37.0", ClientBuild: "2.37.0",
		Architectures: []string{"amd64"}, AllowedOperations: []string{"replaceEqualLength"},
		Backup:       profile.BackupRule{Required: true, Scope: "bundle"},
		Verification: profile.VerificationRule{RecomputeHashes: true, ExpectedSignature: "any"},
		Rollback:     profile.RollbackRule{Strategy: "restoreBackup"},
		TestStatus:   profile.TestStatus{State: "synthetic"},
		Targets: []profile.Target{{
			Path: "resources/bin/language_server.exe", OriginalSHA256: original,
			ExpectedSHA256: core.SHA256Bytes(patched),
			Operations: []profile.Operation{
				{Op: "replaceEqualLength", From: "ineligible", To: "inexigible", Occurrences: &one},
				{Op: "replaceEqualLength", From: "https_proxy", To: "AG_LS_PROXY", Occurrences: &one},
			},
		}},
	}
	server := New("test", []string{base}, []profile.Profile{p}, core.Store{Root: filepath.Join(base, "Backups")})
	server.Env = fakeEnv{}
	return server, root
}

func TestStateListsInstallation(t *testing.T) {
	server, root := setup(t)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, httptest.NewRequest("GET", "/api/state", nil))
	if recorder.Code != 200 {
		t.Fatalf("status %d", recorder.Code)
	}
	var view stateView
	if err := json.Unmarshal(recorder.Body.Bytes(), &view); err != nil {
		t.Fatal(err)
	}
	if len(view.Installations) != 1 {
		t.Fatalf("expected one installation, got %d", len(view.Installations))
	}
	if view.Installations[0].Assessment.State != "available" {
		t.Fatalf("unexpected state %s", view.Installations[0].Assessment.State)
	}
	if !strings.Contains(view.Installations[0].Install.Root, root) {
		t.Fatal("wrong root")
	}
}

func TestActionsRequireToken(t *testing.T) {
	server, root := setup(t)
	body, _ := json.Marshal(map[string]any{"root": root, "dryRun": true})
	request := httptest.NewRequest("POST", "/api/apply", bytes.NewReader(body))
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, request)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("expected 403, got %d", recorder.Code)
	}
}

func TestDryRunThroughHTTP(t *testing.T) {
	server, root := setup(t)
	body, _ := json.Marshal(map[string]any{"root": root, "dryRun": true})
	request := httptest.NewRequest("POST", "/api/apply", bytes.NewReader(body))
	request.Header.Set("X-Gravity-Token", server.Token)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, request)
	if recorder.Code != 200 {
		t.Fatalf("status %d: %s", recorder.Code, recorder.Body.String())
	}
	data, err := os.ReadFile(filepath.Join(root, "resources", "bin", "language_server.exe"))
	if err != nil || string(data) != fixtureBody {
		t.Fatal("dry run changed the files")
	}
}

func TestPageCarriesToken(t *testing.T) {
	server, _ := setup(t)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, httptest.NewRequest("GET", "/", nil))
	if !strings.Contains(recorder.Body.String(), server.Token) {
		t.Fatal("page does not carry the token")
	}
	if !strings.Contains(recorder.Body.String(), "Gravity Unlocker") {
		t.Fatal("page content missing")
	}
}

func TestDeriveThroughHTTP(t *testing.T) {
	server, root := setup(t)
	// Remove the shipped profile so the build looks unsupported.
	server.Profiles = nil
	server.ProfilesDir = t.TempDir()

	body, _ := json.Marshal(map[string]any{"root": root})
	request := httptest.NewRequest("POST", "/api/derive", bytes.NewReader(body))
	request.Header.Set("X-Gravity-Token", server.Token)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, request)
	if recorder.Code != 200 {
		t.Fatalf("derive failed: %d %s", recorder.Code, recorder.Body.String())
	}
	if len(server.Profiles) != 1 {
		t.Fatalf("derived profile not loaded: %d", len(server.Profiles))
	}

	stateRecorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(stateRecorder, httptest.NewRequest("GET", "/api/state", nil))
	var view stateView
	if err := json.Unmarshal(stateRecorder.Body.Bytes(), &view); err != nil {
		t.Fatal(err)
	}
	if view.Installations[0].Assessment.State != "available" {
		t.Fatalf("expected available after derive, got %s", view.Installations[0].Assessment.State)
	}
}

func TestDeriveRefusesModifiedClient(t *testing.T) {
	server, root := setup(t)
	server.Profiles = nil
	server.ProfilesDir = t.TempDir()
	server.Env = fakeEnv{signature: "local"}

	body, _ := json.Marshal(map[string]any{"root": root})
	request := httptest.NewRequest("POST", "/api/derive", bytes.NewReader(body))
	request.Header.Set("X-Gravity-Token", server.Token)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, request)
	if recorder.Code != 409 {
		t.Fatalf("a modified client must not produce a profile, got %d", recorder.Code)
	}
}

func TestReportEndpointExplainsState(t *testing.T) {
	server, _ := setup(t)
	recorder := httptest.NewRecorder()
	request := httptest.NewRequest("POST", "/api/report", nil)
	request.Header.Set("X-Gravity-Token", server.Token)
	server.Handler().ServeHTTP(recorder, request)
	if recorder.Code != 200 {
		t.Fatalf("report failed: %d", recorder.Code)
	}
	body := recorder.Body.String()
	if !strings.Contains(body, "Gravity Unlocker") || !strings.Contains(body, "Что делать") {
		t.Fatalf("report does not explain the state:\n%s", body)
	}
}

func TestReportRequiresToken(t *testing.T) {
	server, _ := setup(t)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, httptest.NewRequest("POST", "/api/report", nil))
	if recorder.Code == 200 {
		t.Fatal("report must not be readable without the token")
	}
}

// A fresh machine has no backups directory. The page reads .length on this
// value, so null here used to stop the panel mid-render with
// "Cannot read properties of null (reading 'length')".
func TestStateNeverSendsNullBackups(t *testing.T) {
	server, _ := setup(t)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, httptest.NewRequest("GET", "/api/state", nil))
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(recorder.Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	if string(raw["backups"]) == "null" {
		t.Fatalf("backups must be a list, got null: %s", recorder.Body.String())
	}
	var backups []core.Manifest
	if err := json.Unmarshal(raw["backups"], &backups); err != nil {
		t.Fatalf("backups is not a list: %v", err)
	}
	if len(backups) != 0 {
		t.Fatalf("expected no backups on a fresh machine, got %d", len(backups))
	}
}

// The panel must not dereference a list the server may not send. This is the
// exact shape that produced "Cannot read properties of null (reading 'length')"
// and left the person with a headline and a raw exception instead of advice.
func TestPageGuardsEmptyBackups(t *testing.T) {
	if !strings.Contains(pageHTML, "state.backups || []") {
		t.Fatal("page.html reads state.backups without an empty-list guard")
	}
}

// Antigravity IDE is a different product: the panel must refuse it by name
// instead of trying to patch a client that has no language server.
func TestDeriveRefusesIDE(t *testing.T) {
	base := t.TempDir()
	root := filepath.Join(base, "Antigravity IDE")
	if err := os.MkdirAll(filepath.Join(root, "resources", "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	header := make([]byte, 0x100)
	header[0], header[1] = 'M', 'Z'
	header[0x3c] = 0x40
	copy(header[0x40:], []byte{'P', 'E', 0, 0, 0x64, 0x86})
	if err := os.WriteFile(filepath.Join(root, "Antigravity IDE.exe"), header, 0o755); err != nil {
		t.Fatal(err)
	}
	server := New("test", []string{base}, nil, core.Store{Root: filepath.Join(base, "Backups")})
	server.Env = fakeEnv{}

	body, _ := json.Marshal(map[string]any{"root": root})
	request := httptest.NewRequest("POST", "/api/derive", bytes.NewReader(body))
	request.Header.Set("X-Gravity-Token", server.Token)
	recorder := httptest.NewRecorder()
	server.Handler().ServeHTTP(recorder, request)

	if recorder.Code != 422 {
		t.Fatalf("expected 422 for the IDE, got %d %s", recorder.Code, recorder.Body.String())
	}
	if !strings.Contains(recorder.Body.String(), "Antigravity IDE") {
		t.Fatalf("the refusal should name the product: %s", recorder.Body.String())
	}
}
