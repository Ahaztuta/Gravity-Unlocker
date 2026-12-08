// Package sysenv adapts the transaction to the operating system. The same file
// compiles everywhere; only the few platform-specific calls branch at runtime.
package sysenv

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"gravityunlocker/internal/core"
)

type Env struct {
	LockDir string
}

func (e Env) lockDir() string {
	if e.LockDir != "" {
		return e.LockDir
	}
	base, err := os.UserCacheDir()
	if err != nil {
		base = os.TempDir()
	}
	return filepath.Join(base, "GravityUnlocker", "locks")
}

func (e Env) Lock(install core.Install) (func(), error) {
	key := core.SHA256Bytes([]byte(strings.ToLower(install.Root)))[:16]
	return core.AcquireLock(e.lockDir(), key, core.StaleAfter)
}

// QuitApp asks the client to close. A client that is not running is not an error.
func (e Env) QuitApp(install core.Install) error {
	var command *exec.Cmd
	if runtime.GOOS == "windows" {
		command = exec.Command("taskkill", "/IM", filepath.Base(install.Executable))
	} else {
		command = exec.Command("pkill", "-f", filepath.Base(install.Executable))
	}
	_ = command.Run()
	// Windows releases the file handles a moment after the window closes, and a
	// rename while they are still open fails with "Access is denied". Waiting
	// here turns that into either a success or an honest error.
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		if !processRunning(filepath.Base(install.Executable)) {
			return nil
		}
		time.Sleep(300 * time.Millisecond)
	}
	return fmt.Errorf("Antigravity did not close: close it manually and try again")
}

// processRunning asks the operating system, rather than guessing from the exit
// code of taskkill, which also fails when the process was already gone.
func processRunning(name string) bool {
	var command *exec.Cmd
	if runtime.GOOS == "windows" {
		command = exec.Command("tasklist", "/FI", "IMAGENAME eq "+name, "/NH")
	} else {
		command = exec.Command("pgrep", "-f", name)
	}
	output, err := command.Output()
	if err != nil {
		return false
	}
	text := strings.ToLower(string(output))
	if runtime.GOOS == "windows" {
		return strings.Contains(text, strings.ToLower(name))
	}
	return strings.TrimSpace(text) != ""
}

func (e Env) LaunchApp(install core.Install) error {
	command := exec.Command(install.Executable)
	command.Dir = install.Root
	if err := command.Start(); err != nil {
		return err
	}
	go func() { _ = command.Wait() }()
	return nil
}

// VerifySignature reports the Authenticode state of a file.
//
// On Windows it asks the system through PowerShell, which is always present;
// a native WinVerifyTrust binding can replace it later without touching callers.
func (e Env) VerifySignature(path string) (core.Signature, error) {
	if runtime.GOOS != "windows" {
		return core.Signature{Status: "unknown", Detail: "signature verification is only available on Windows"}, nil
	}
	escaped := strings.ReplaceAll(path, "'", "''")
	script := fmt.Sprintf("(Get-AuthenticodeSignature -LiteralPath '%s').Status; (Get-AuthenticodeSignature -LiteralPath '%s').SignerCertificate.Subject", escaped, escaped)
	command := exec.Command("powershell", "-NoProfile", "-NonInteractive", "-Command", script)
	output, err := command.Output()
	if err != nil {
		return core.Signature{Status: "unknown", Detail: err.Error()}, nil
	}
	lines := strings.Split(strings.TrimSpace(string(output)), "\n")
	status := strings.TrimSpace(lines[0])
	subject := ""
	if len(lines) > 1 {
		subject = strings.TrimSpace(lines[1])
	}
	result := core.Signature{Detail: subject}
	switch status {
	case "Valid":
		if strings.Contains(subject, "Google") {
			result.Status = "originalGoogle"
		} else {
			result.Status = "local"
		}
	case "NotSigned":
		result.Status = "unsigned"
	default:
		result.Status = "invalid"
	}
	return result, nil
}

// ReplaceBundle swaps the installation with the prepared copy. The old bundle is
// kept until the new one is in place.
func (e Env) ReplaceBundle(current, staged string) error {
	old := current + ".gravity-old"
	_ = os.RemoveAll(old)
	if err := renameWithRetry(current, old); err != nil {
		return fmt.Errorf("cannot move the current bundle aside: %w", err)
	}
	if err := renameWithRetry(staged, current); err != nil {
		// Put the original back so the user is never left without a working
		// installation, then report the real reason.
		_ = os.Rename(old, current)
		return fmt.Errorf("cannot put the prepared bundle in place: %w", err)
	}
	// A leftover copy is not fatal: it is cleaned up on the next run and is
	// excluded from discovery.
	_ = os.RemoveAll(old)
	return nil
}

// renameWithRetry retries a directory rename. On Windows an antivirus scanner
// or a just-closed process can hold a handle for a few hundred milliseconds,
// and the first attempt then fails with a sharing violation.
func renameWithRetry(from, to string) error {
	var err error
	for attempt := 0; attempt < 10; attempt++ {
		if err = os.Rename(from, to); err == nil {
			return nil
		}
		time.Sleep(300 * time.Millisecond)
	}
	return err
}
