// Package profile describes the compatibility profile format.
//
// The format is shared with the macOS build byte for byte, so a profile written
// for one platform can be inspected by the other.
package profile

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

const SchemaVersion = 1

type Operation struct {
	Op          string `json:"op"`
	From        string `json:"from,omitempty"`
	To          string `json:"to,omitempty"`
	Occurrences *int   `json:"occurrences,omitempty"`
	Offset      *int   `json:"offset,omitempty"`
	Expected    string `json:"expected,omitempty"`
	Replacement string `json:"replacement,omitempty"`
	Mode        *int   `json:"mode,omitempty"`
}

type Target struct {
	Path           string      `json:"path"`
	OriginalSHA256 string      `json:"originalSHA256"`
	ExpectedSHA256 string      `json:"expectedSHA256"`
	SignedSHA256   string      `json:"signedSHA256,omitempty"`
	ExpectedMode   *int        `json:"expectedMode,omitempty"`
	Operations     []Operation `json:"operations"`
}

// AcceptedHashes lists every checksum that means "this target matches".
func (t Target) AcceptedHashes() map[string]bool {
	hashes := map[string]bool{t.ExpectedSHA256: true}
	if t.SignedSHA256 != "" {
		hashes[t.SignedSHA256] = true
	}
	return hashes
}

type Conditions struct {
	MinimumMacOS                 string `json:"minimumMacOS,omitempty"`
	RequiresValidGoogleSignature *bool  `json:"requiresValidGoogleSignature,omitempty"`
	RequiresProcessesStopped     *bool  `json:"requiresProcessesStopped,omitempty"`
	Notes                        string `json:"notes,omitempty"`
}

type BackupRule struct {
	Required bool   `json:"required"`
	Scope    string `json:"scope"`
}

type VerificationRule struct {
	RecomputeHashes   bool   `json:"recomputeHashes"`
	ExpectedSignature string `json:"expectedSignature"`
}

type RollbackRule struct {
	Strategy string `json:"strategy"`
}

type TestStatus struct {
	State      string   `json:"state"`
	VerifiedOn []string `json:"verifiedOn"`
	Notes      string   `json:"notes"`
}

type Profile struct {
	SchemaVersion     int              `json:"schemaVersion"`
	ID                string           `json:"id"`
	DisplayName       string           `json:"displayName"`
	AppType           string           `json:"appType"`
	ClientVersion     string           `json:"clientVersion"`
	ClientBuild       string           `json:"clientBuild"`
	Architectures     []string         `json:"architectures"`
	AllowedOperations []string         `json:"allowedOperations"`
	Conditions        Conditions       `json:"conditions"`
	Backup            BackupRule       `json:"backup"`
	Verification      VerificationRule `json:"verification"`
	Rollback          RollbackRule     `json:"rollback"`
	TestStatus        TestStatus       `json:"testStatus"`
	Targets           []Target         `json:"targets"`
}

type Issue struct {
	ProfileID string `json:"profileID"`
	Severity  string `json:"severity"`
	Code      string `json:"code"`
	Message   string `json:"message"`
}

type Rejected struct {
	Name   string  `json:"name"`
	Issues []Issue `json:"issues"`
}

type Catalog struct {
	Profiles []Profile  `json:"profiles"`
	Issues   []Issue    `json:"issues"`
	Rejected []Rejected `json:"rejected"`
	Search   []string   `json:"searchedDirectories"`
}

var idPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`)
var hexPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

func ValidSHA256(value string) bool { return hexPattern.MatchString(value) }

func isASCII(value string) bool {
	for i := 0; i < len(value); i++ {
		if value[i] > 127 {
			return false
		}
	}
	return true
}

// Validate mirrors the macOS validator: the same rules, the same codes.
func (p Profile) Validate() []Issue {
	var issues []Issue
	add := func(code, message string) {
		issues = append(issues, Issue{ProfileID: p.ID, Severity: "error", Code: code, Message: message})
	}
	if p.SchemaVersion != SchemaVersion {
		add("schemaVersion", fmt.Sprintf("unsupported profile schema %d", p.SchemaVersion))
	}
	if !idPattern.MatchString(p.ID) {
		add("id", "identifier must be 1-64 characters of [a-z0-9-] and must not start with a dash")
	}
	if strings.TrimSpace(p.DisplayName) == "" {
		add("displayName", "profile needs a display name")
	}
	if p.ClientVersion == "" || p.ClientBuild == "" {
		add("client", "profile must name the client version and build")
	}
	if len(p.Architectures) == 0 {
		add("architectures", "at least one architecture is required")
	}
	for _, arch := range p.Architectures {
		if arch != "amd64" && arch != "arm64" && arch != "x86_64" && arch != "universal" && arch != "386" {
			add("architectures", "unknown architecture "+arch)
		}
	}
	if len(p.Targets) == 0 {
		add("targets", "at least one target is required")
	}
	if p.Backup.Scope != "bundle" {
		add("backup.scope", "only whole-bundle backups are supported")
	}
	switch p.Rollback.Strategy {
	case "restoreBackup", "reversePatch":
	default:
		add("rollback.strategy", "unknown rollback strategy")
	}
	switch p.TestStatus.State {
	case "synthetic", "verified", "unverified", "derived":
	default:
		add("testStatus.state", "test status must be synthetic, unverified, derived or verified")
	}
	seen := map[string]bool{}
	for _, target := range p.Targets {
		issues = append(issues, validateTarget(p, target)...)
		key := strings.ToLower(target.Path)
		if seen[key] {
			add("target.duplicate", "target path "+target.Path+" is declared twice")
		}
		seen[key] = true
	}
	return issues
}

func validateTarget(p Profile, t Target) []Issue {
	var issues []Issue
	add := func(code, message string) {
		issues = append(issues, Issue{ProfileID: p.ID, Severity: "error", Code: code, Message: message})
	}
	if t.Path == "" || strings.HasPrefix(t.Path, "/") || strings.HasPrefix(t.Path, `\`) ||
		strings.Contains(t.Path, "..") || strings.Contains(t.Path, `\`) ||
		strings.HasSuffix(t.Path, "/") || strings.Contains(t.Path, "//") || strings.Contains(t.Path, "./") {
		add("target.path", "target path must be normalised and relative: "+t.Path)
	}
	if !ValidSHA256(t.OriginalSHA256) {
		add("target.originalSHA256", "original checksum of "+t.Path+" must be 64 lowercase hex characters")
	}
	if !ValidSHA256(t.ExpectedSHA256) {
		add("target.expectedSHA256", "expected checksum of "+t.Path+" must be 64 lowercase hex characters")
	}
	if t.OriginalSHA256 == t.ExpectedSHA256 {
		add("target.checksums", "target "+t.Path+" declares identical original and expected checksums")
	}
	if t.SignedSHA256 != "" && !ValidSHA256(t.SignedSHA256) {
		add("target.signedSHA256", "signed checksum of "+t.Path+" must be 64 lowercase hex characters")
	}
	if len(t.Operations) == 0 {
		add("target.operations", "target "+t.Path+" has no operations")
	}
	allowed := map[string]bool{}
	for _, name := range p.AllowedOperations {
		allowed[name] = true
	}
	for _, op := range t.Operations {
		if !allowed[op.Op] {
			add("operation.disallowed", "operation "+op.Op+" is not listed in allowedOperations")
		}
		issues = append(issues, validateOperation(op, t.Path)...)
	}
	return issues
}

func validateOperation(op Operation, path string) []Issue {
	var issues []Issue
	add := func(code, message string) {
		issues = append(issues, Issue{ProfileID: path, Severity: "error", Code: code, Message: message})
	}
	switch op.Op {
	case "replaceEqualLength":
		if op.From == "" || op.To == "" {
			add("operation.empty", "replaceEqualLength needs non-empty from and to")
			return issues
		}
		if !isASCII(op.From) || !isASCII(op.To) {
			add("operation.encoding", "replaceEqualLength only accepts ASCII literals")
		}
		if len(op.From) != len(op.To) {
			add("operation.length", "replaceEqualLength must preserve length")
		}
		if op.From == op.To {
			add("operation.identity", "replaceEqualLength replaces a literal with itself")
		}
		if op.Occurrences != nil && *op.Occurrences < 1 {
			add("operation.occurrences", "at least one occurrence must be expected")
		}
	case "replaceAtOffset":
		if op.Offset == nil || *op.Offset < 0 {
			add("operation.offset", "replaceAtOffset needs a non-negative offset")
			return issues
		}
		if op.Expected == "" || op.Replacement == "" || len(op.Expected) != len(op.Replacement) {
			add("operation.length", "replaceAtOffset must preserve byte length")
		}
	case "setPosixPermissions":
		if op.Mode == nil || *op.Mode < 0 || *op.Mode > 0o7777 {
			add("operation.mode", "setPosixPermissions needs a valid mode")
		}
	default:
		add("operation.unknown", "unknown operation "+op.Op)
	}
	return issues
}

// LoadDir reads every *.json profile in a directory. Unreadable or invalid
// files are reported, never fatal.
func LoadDir(dir string) ([]Profile, []Rejected) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, nil
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	var profiles []Profile
	var rejected []Rejected
	seen := map[string]Profile{}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasSuffix(strings.ToLower(name), ".json") || entry.IsDir() {
			continue
		}
		path := filepath.Join(dir, name)
		info, err := entry.Info()
		if err != nil || info.Size() > 1<<20 {
			rejected = append(rejected, Rejected{Name: name, Issues: []Issue{{Severity: "error", Code: "size", Message: "profile is unreadable or too large"}}})
			continue
		}
		data, err := os.ReadFile(path)
		if err != nil {
			rejected = append(rejected, Rejected{Name: name, Issues: []Issue{{Severity: "error", Code: "read", Message: err.Error()}}})
			continue
		}
		var p Profile
		decoder := json.NewDecoder(strings.NewReader(string(data)))
		decoder.DisallowUnknownFields()
		if err := decoder.Decode(&p); err != nil {
			rejected = append(rejected, Rejected{Name: name, Issues: []Issue{{Severity: "error", Code: "decode", Message: err.Error()}}})
			continue
		}
		issues := p.Validate()
		if len(issues) > 0 {
			rejected = append(rejected, Rejected{Name: name, Issues: issues})
			continue
		}
		if previous, ok := seen[p.ID]; ok {
			if previous.DisplayName != p.DisplayName {
				rejected = append(rejected, Rejected{Name: name, Issues: []Issue{{ProfileID: p.ID, Severity: "error", Code: "duplicate", Message: "duplicate identifier with different content"}}})
			}
			continue
		}
		seen[p.ID] = p
		profiles = append(profiles, p)
	}
	sort.Slice(profiles, func(i, j int) bool { return profiles[i].ID < profiles[j].ID })
	return profiles, rejected
}
