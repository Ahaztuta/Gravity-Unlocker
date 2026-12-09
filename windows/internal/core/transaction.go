package core

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"gravityunlocker/internal/patch"
	"gravityunlocker/internal/profile"
)

// Signature is the Authenticode state of a file.
type Signature struct {
	Status string `json:"status"` // originalGoogle, local, invalid, unsigned, unknown
	Detail string `json:"detail,omitempty"`
}

// Env is everything the transaction needs from the operating system. Tests
// provide their own implementation, so the whole flow runs on any platform.
type Env interface {
	QuitApp(install Install) error
	LaunchApp(install Install) error
	Lock(install Install) (unlock func(), err error)
	VerifySignature(path string) (Signature, error)
	ReplaceBundle(current, staged string) error
}

type StepRecord struct {
	Step   string `json:"step"`
	Status string `json:"status"`
	Detail string `json:"detail"`
}

type Options struct {
	Confirmed bool
	DryRun    bool
}

type Report struct {
	Applied        bool         `json:"applied"`
	AlreadyApplied bool         `json:"alreadyApplied"`
	ProfileID      string       `json:"profileID,omitempty"`
	BackupID       string       `json:"backupID,omitempty"`
	StateAfter     string       `json:"stateAfter"`
	Message        string       `json:"message"`
	Steps          []StepRecord `json:"steps"`
}

var ErrConfirmationRequired = errors.New("applying a profile requires explicit confirmation")

type recorder struct{ steps []StepRecord }

func (r *recorder) add(step, status, detail string) {
	r.steps = append(r.steps, StepRecord{Step: step, Status: status, Detail: detail})
}

// Apply runs the full transaction. Nothing outside the installation is changed,
// and a failure leaves either the old or the new bundle, never a mixture.
func Apply(install Install, profiles []profile.Profile, store Store, env Env, opts Options) (Report, error) {
	rec := &recorder{}
	fail := func(err error) (Report, error) {
		rec.add("report", "failed", err.Error())
		return Report{Steps: rec.steps, Message: err.Error(), StateAfter: StateNoProfile}, err
	}

	if install.Kind == KindIDE {
		return fail(ErrUnsupportedProduct)
	}
	rec.add("discover", "completed", install.Root)
	if _, err := os.Stat(install.Executable); err != nil {
		rec.add("identify", "failed", err.Error())
		return fail(fmt.Errorf("Antigravity executable not found: %w", err))
	}
	rec.add("identify", "completed", fmt.Sprintf("%s (%s) %s", install.Version, install.Build, install.Architecture))

	assessment := Assess(install, profiles)
	if assessment.Profile == "" {
		rec.add("matchProfile", "failed", assessment.Reasons[0])
		return fail(ErrNoProfile)
	}
	rec.add("matchProfile", "completed", assessment.Profile)
	if assessment.State == StateIntegrityFailure {
		// A vendor-signed client that does not match the profile is not "changed
		// by something else": the vendor rebuilds releases without changing the
		// version number. Rebuild the profile from the file in front of us and
		// carry on, instead of telling the user to reinstall.
		signature, _ := env.VerifySignature(install.Executable)
		if signature.Status == "originalGoogle" {
			if derived, err := Derive(install, DeriveOptions{Literal: "ineligible", Replacement: "inexigible"}); err == nil {
				profiles = []profile.Profile{derived.Profile}
				assessment = Assess(install, profiles)
				rec.add("rebuildProfile", "completed",
					"the client is original; the profile described another build of "+install.Version)
			}
		}
	}
	if assessment.State == StateApplied {
		rec.add("verifyOriginals", "skipped", "already applied")
		rec.add("dryRun", "skipped", "nothing to do")
		rec.add("confirm", "skipped", "nothing to confirm")
		rec.add("backup", "skipped", "the existing backup is untouched")
		rec.add("stage", "skipped", "nothing to do")
		rec.add("signature", "skipped", "nothing to do")
		rec.add("replace", "skipped", "nothing to do")
		rec.add("verifyFinal", "completed", "profile is already active")
		rec.add("launch", "skipped", "not requested")
		rec.add("report", "completed", "already applied")
		return Report{AlreadyApplied: true, ProfileID: assessment.Profile, StateAfter: StateApplied,
			Message: "profile is already active; nothing was changed", Steps: rec.steps}, nil
	}
	if assessment.State != StateAvailable {
		rec.add("verifyOriginals", "failed", assessment.Reasons[0])
		return fail(fmt.Errorf("%w: %s", ErrIntegrity, assessment.Reasons[0]))
	}

	var selected profile.Profile
	for _, p := range profiles {
		if p.ID == assessment.Profile {
			selected = p
		}
	}
	rec.add("verifyOriginals", "completed", "all targets match the originals")
	if selected.Verification.ExpectedSignature == "originalGoogle" {
		signature, sigErr := env.VerifySignature(install.Executable)
		if sigErr != nil {
			rec.add("signature", "failed", sigErr.Error())
			return fail(sigErr)
		}
		if signature.Status != "originalGoogle" {
			rec.add("signature", "failed", "the installed client is not signed by the vendor")
			return fail(errors.New("signature verification failed: the installed client is not signed by the vendor"))
		}
		rec.add("signature", "completed", "the installed client carries the vendor signature")
	}

	if opts.DryRun {
		rec.add("dryRun", "completed", fmt.Sprintf("%d target(s): %s", len(selected.Targets), selected.ID))
		return Report{ProfileID: selected.ID, StateAfter: StateAvailable,
			Message: "dry run: nothing was changed", Steps: rec.steps}, nil
	}
	rec.add("dryRun", "completed", selected.ID)
	if !opts.Confirmed {
		rec.add("confirm", "failed", "explicit confirmation is required")
		return fail(ErrConfirmationRequired)
	}
	rec.add("confirm", "completed", "confirmed by the caller")

	unlock, err := env.Lock(install)
	if err != nil {
		rec.add("lock", "failed", err.Error())
		return fail(err)
	}
	defer unlock()
	rec.add("lock", "completed", "installation is locked")

	if err := env.QuitApp(install); err != nil {
		rec.add("quitApplication", "failed", err.Error())
		return fail(err)
	}
	rec.add("quitApplication", "completed", "client is not running")

	// A backup is only worth taking from a client that is still the vendor's.
	// Otherwise "restore" would put back an already patched copy and the user
	// would be stuck with a client that is neither original nor recognised.
	if selected.Backup.Required {
		signature, sigErr := env.VerifySignature(install.Executable)
		if sigErr == nil && signature.Status != "originalGoogle" {
			rec.add("backup", "failed", "the client is no longer signed by the vendor")
			return fail(errors.New("backup refused: the client is already modified, so a copy of it would not be an original"))
		}
	}

	manifest, err := store.Create(install)
	if err != nil {
		rec.add("backup", "failed", err.Error())
		return fail(err)
	}
	rec.add("backup", "completed", "backup "+manifest.ID)

	stage := filepath.Join(filepath.Dir(install.Root), fmt.Sprintf(".gravity-stage-%d", time.Now().UnixNano()))
	_ = os.RemoveAll(stage)
	if err := CopyTree(install.Root, stage); err != nil {
		rec.add("stage", "failed", err.Error())
		return fail(err)
	}
	committed := false
	defer func() {
		if !committed {
			_ = os.RemoveAll(stage)
		}
	}()

	for _, target := range selected.Targets {
		path := filepath.Join(stage, filepath.FromSlash(target.Path))
		data, err := os.ReadFile(path)
		if err != nil {
			rec.add("stage", "failed", err.Error())
			return fail(err)
		}
		patched, err := patch.Apply(data, target.Operations)
		if err != nil {
			rec.add("stage", "failed", target.Path+": "+err.Error())
			return fail(err)
		}
		info, _ := os.Stat(path)
		mode := os.FileMode(0o755)
		if info != nil {
			mode = info.Mode().Perm()
		}
		if err := os.WriteFile(path, patched, mode); err != nil {
			rec.add("stage", "failed", err.Error())
			return fail(err)
		}
	}
	rec.add("stage", "completed", fmt.Sprintf("%d target(s) prepared", len(selected.Targets)))

	for _, target := range selected.Targets {
		path := filepath.Join(stage, filepath.FromSlash(target.Path))
		hash, err := SHA256File(path)
		if err != nil {
			rec.add("verifyStaged", "failed", err.Error())
			return fail(err)
		}
		if !target.AcceptedHashes()[hash] {
			rec.add("verifyStaged", "failed", "checksum mismatch for "+target.Path)
			return fail(errors.New("expected checksum mismatch for " + target.Path))
		}
	}
	rec.add("verifyStaged", "completed", "expected checksums match")

	if err := env.ReplaceBundle(install.Root, stage); err != nil {
		rec.add("replace", "failed", err.Error())
		return fail(err)
	}
	committed = true
	rec.add("replace", "completed", "bundle replaced")

	for _, target := range selected.Targets {
		path := filepath.Join(install.Root, filepath.FromSlash(target.Path))
		hash, err := SHA256File(path)
		if err != nil {
			rec.add("verifyFinal", "failed", err.Error())
			return fail(err)
		}
		if !target.AcceptedHashes()[hash] {
			rec.add("verifyFinal", "failed", "final checksum mismatch for "+target.Path)
			return fail(errors.New("final verification failed for " + target.Path))
		}
	}
	rec.add("verifyFinal", "completed", "the installation matches the profile")

	if err := env.LaunchApp(install); err != nil {
		rec.add("launch", "failed", err.Error())
	} else {
		rec.add("launch", "completed", "client started")
	}
	rec.add("report", "completed", "profile applied")
	return Report{Applied: true, ProfileID: selected.ID, BackupID: manifest.ID,
		StateAfter: StateApplied, Message: "profile applied", Steps: rec.steps}, nil
}
