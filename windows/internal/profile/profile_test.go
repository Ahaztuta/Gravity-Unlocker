package profile

import (
	"os"
	"path/filepath"
	"testing"
)

func TestLoadsTheMacOSProfileUnchanged(t *testing.T) {
	// The format is shared with the macOS build: this file must load and validate
	// here without any conversion.
	path := filepath.Join("..", "..", "..", "Sources", "GravityCore", "Resources", "Profiles",
		"synthetic-desktop-demo.json")
	if _, err := os.Stat(path); err != nil {
		t.Skip("macOS fixture is not available in this checkout")
	}
	dir := t.TempDir()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "macos.json"), data, 0o644); err != nil {
		t.Fatal(err)
	}
	profiles, rejected := LoadDir(dir)
	if len(rejected) != 0 {
		t.Fatalf("macOS profile was rejected: %+v", rejected)
	}
	if len(profiles) != 1 || profiles[0].ID != "synthetic-desktop-demo" {
		t.Fatalf("unexpected profiles: %+v", profiles)
	}
	if len(profiles[0].Targets) != 1 || profiles[0].Targets[0].Operations[0].From != "ineligible" {
		t.Fatalf("operations were not parsed: %+v", profiles[0].Targets)
	}
}

func TestRejectsBadProfiles(t *testing.T) {
	dir := t.TempDir()
	cases := map[string]string{
		"schema.json":  `{"schemaVersion":2,"id":"x","displayName":"x","appType":"desktop","clientVersion":"1","clientBuild":"1","architectures":["amd64"],"allowedOperations":[],"conditions":{},"backup":{"required":true,"scope":"bundle"},"verification":{"recomputeHashes":true,"expectedSignature":"any"},"rollback":{"strategy":"restoreBackup"},"testStatus":{"state":"synthetic","verifiedOn":[],"notes":""},"targets":[]}`,
		"path.json":    `{"schemaVersion":1,"id":"p","displayName":"x","appType":"desktop","clientVersion":"1","clientBuild":"1","architectures":["amd64"],"allowedOperations":["replaceEqualLength"],"conditions":{},"backup":{"required":true,"scope":"bundle"},"verification":{"recomputeHashes":true,"expectedSignature":"any"},"rollback":{"strategy":"restoreBackup"},"testStatus":{"state":"synthetic","verifiedOn":[],"notes":""},"targets":[{"path":"../../evil.exe","originalSHA256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expectedSHA256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","operations":[{"op":"replaceEqualLength","from":"a","to":"b"}]}]}`,
		"unknown.json": `{"schemaVersion":1,"id":"u","displayName":"x","appType":"desktop","clientVersion":"1","clientBuild":"1","architectures":["amd64"],"allowedOperations":["replaceEqualLength"],"conditions":{},"backup":{"required":true,"scope":"bundle"},"verification":{"recomputeHashes":true,"expectedSignature":"any"},"rollback":{"strategy":"restoreBackup"},"testStatus":{"state":"synthetic","verifiedOn":[],"notes":""},"targets":[{"path":"a.exe","originalSHA256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expectedSHA256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","operations":[{"op":"runShell","command":"calc"}]}]}`,
	}
	for name, content := range cases {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	profiles, rejected := LoadDir(dir)
	if len(profiles) != 0 {
		t.Fatalf("bad profiles were accepted: %+v", profiles)
	}
	if len(rejected) != 3 {
		t.Fatalf("expected three rejections, got %d: %+v", len(rejected), rejected)
	}
}

func TestArchitectures(t *testing.T) {
	p := Profile{SchemaVersion: 1, ID: "a", DisplayName: "a", ClientVersion: "1", ClientBuild: "1",
		Architectures: []string{"amd64", "arm64"}, AllowedOperations: []string{"replaceEqualLength"},
		Backup: BackupRule{Scope: "bundle"}, Rollback: RollbackRule{Strategy: "restoreBackup"},
		TestStatus: TestStatus{State: "synthetic"},
		Targets: []Target{{Path: "a.exe",
			OriginalSHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
			ExpectedSHA256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
			Operations:     []Operation{{Op: "replaceEqualLength", From: "a", To: "b"}}}}}
	if issues := p.Validate(); len(issues) != 0 {
		t.Fatalf("unexpected issues: %+v", issues)
	}
}
