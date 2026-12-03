package core

import (
	"fmt"
	"os"
	"path/filepath"

	"gravityunlocker/internal/profile"
)

// Assess compares the installation with every profile that matches its version,
// build and architecture. It only reads.
func Assess(install Install, profiles []profile.Profile) Assessment {
	var candidates []profile.Profile
	for _, p := range profiles {
		if p.ClientVersion != install.Version || p.ClientBuild != install.Build {
			continue
		}
		archMatch := false
		for _, arch := range p.Architectures {
			if arch == install.Architecture || arch == "universal" {
				archMatch = true
			}
		}
		if archMatch {
			candidates = append(candidates, p)
		}
	}
	if len(candidates) == 0 {
		return Assessment{State: StateNoProfile, Reasons: []string{
			fmt.Sprintf("no profile matches Antigravity %s (%s) on %s", install.Version, install.Build, install.Architecture),
		}}
	}
	for _, p := range candidates {
		inspection := inspectTargets(install, p)
		state := classify(inspection)
		if state == StateApplied || state == StateAvailable {
			return Assessment{State: state, Profile: p.ID, Targets: inspection,
				Reasons: []string{reasonFor(state)}}
		}
	}
	inspection := inspectTargets(install, candidates[0])
	return Assessment{State: classify(inspection), Profile: candidates[0].ID,
		Targets: inspection, Reasons: []string{reasonFor(classify(inspection))}}
}

func reasonFor(state string) string {
	switch state {
	case StateApplied:
		return "every target already matches the expected checksums"
	case StateAvailable:
		return "all targets still match the original checksums"
	case StatePartial:
		return "some targets are modified and some are not"
	default:
		return "a target matches neither the original nor the expected checksum"
	}
}

func inspectTargets(install Install, p profile.Profile) []TargetInspection {
	out := make([]TargetInspection, 0, len(p.Targets))
	for _, target := range p.Targets {
		path := filepath.Join(install.Root, filepath.FromSlash(target.Path))
		info := TargetInspection{Path: target.Path}
		hash, err := SHA256File(path)
		if err != nil {
			if os.IsNotExist(err) {
				out = append(out, info)
				continue
			}
			out = append(out, info)
			continue
		}
		info.Exists = true
		info.SHA256 = hash
		info.MatchesOriginal = hash == target.OriginalSHA256
		info.MatchesExpected = target.AcceptedHashes()[hash]
		out = append(out, info)
	}
	return out
}

func classify(inspection []TargetInspection) string {
	for _, t := range inspection {
		if !t.Exists || (!t.MatchesOriginal && !t.MatchesExpected) {
			return StateIntegrityFailure
		}
	}
	allExpected, allOriginal := true, true
	for _, t := range inspection {
		if !t.MatchesExpected {
			allExpected = false
		}
		if !t.MatchesOriginal {
			allOriginal = false
		}
	}
	switch {
	case allExpected:
		return StateApplied
	case allOriginal:
		return StateAvailable
	default:
		return StatePartial
	}
}
