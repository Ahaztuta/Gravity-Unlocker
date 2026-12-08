package core

import (
	"strings"
	"testing"

	"gravityunlocker/internal/profile"
)

func TestDiagnoseCoversEveryState(t *testing.T) {
	install := &Install{Root: `C:\Antigravity`, Version: "2.39.0", Architecture: "amd64"}
	cases := []struct {
		state    string
		signature string
		backups  int
		want     string
		canPatch bool
		canDerive bool
		canRestore bool
	}{
		{StateAvailable, "originalGoogle", 0, "Всё готово", true, false, false},
		{StateApplied, "local", 1, "Патч уже применён", false, false, true},
		{StateNoProfile, "originalGoogle", 0, "Нужен патч", false, true, false},
		{StateIntegrityFailure, "originalGoogle", 0, "другой сборки", false, true, false},
		{StateIntegrityFailure, "local", 1, "изменён другой программой", false, false, true},
		{StateIntegrityFailure, "local", 0, "копии оригинала нет", false, false, false},
		{StatePartial, "local", 1, "частично", false, false, true},
	}
	for _, c := range cases {
		d := Diagnose(install, Assessment{State: c.state}, c.signature, c.backups)
		if !strings.Contains(d.Headline, c.want) {
			t.Fatalf("%s/%s: headline %q does not contain %q", c.state, c.signature, d.Headline, c.want)
		}
		if d.CanPatch != c.canPatch || d.CanDerive != c.canDerive || d.CanRestore != c.canRestore {
			t.Fatalf("%s/%s: flags patch=%v derive=%v restore=%v", c.state, c.signature,
				d.CanPatch, d.CanDerive, d.CanRestore)
		}
		if d.Explanation == "" || d.Action == "" {
			t.Fatalf("%s/%s: every state needs an explanation and an action", c.state, c.signature)
		}
	}
}

func TestDiagnoseWithoutInstallation(t *testing.T) {
	d := Diagnose(nil, Assessment{}, "", 0)
	if d.Headline != "Antigravity не найден" {
		t.Fatalf("unexpected headline: %q", d.Headline)
	}
}

func TestReportHasNoPathsToSecrets(t *testing.T) {
	install := &Install{Root: `C:\Antigravity`, Version: "2.39.0", Architecture: "amd64"}
	d := Diagnose(install, Assessment{State: StateAvailable, Profile: "p"}, "originalGoogle", 0)
	text := DiagnosisReport("1.0.0", install, Assessment{State: StateAvailable, Profile: "p"},
		Signature{Status: "originalGoogle"}, 0, d)
	if !strings.Contains(text, "Gravity Unlocker 1.0.0") || !strings.Contains(text, "Всё готово") {
		t.Fatalf("report is missing the basics:\n%s", text)
	}
	if strings.Contains(strings.ToLower(text), "token") {
		t.Fatal("report must not mention tokens")
	}
}

var _ = profile.Profile{}
