package core

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// LockTimings are the numbers that decide when a lock is considered abandoned.
// They are variables so a test can compress them instead of waiting.
var (
	// Heartbeat keeps a long operation from looking abandoned.
	Heartbeat = 20 * time.Second
	// StaleAfter is how old a lock must be, with no heartbeat, to be reclaimed.
	// It is short on purpose: a crashed operation must not block the user for
	// minutes, and the heartbeat proves that a live one is still working.
	StaleAfter = 90 * time.Second
	// UnlockAttempts bounds the retries when removing the lock directory. On
	// Windows an antivirus scanner can hold the directory handle for a moment.
	UnlockAttempts = 20
	UnlockDelay    = 100 * time.Millisecond
)

// AcquireLock takes an exclusive lock for one installation.
//
// A directory is used because mkdir is atomic on every platform this code
// targets. The owner refreshes the directory timestamp while it works, so a
// lock left behind by a killed process is reclaimed after StaleAfter instead of
// blocking the next attempt for ten minutes.
func AcquireLock(directory, key string, staleAfter time.Duration) (func(), error) {
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return nil, err
	}
	path := filepath.Join(directory, key+".lock")
	for attempt := 0; attempt < 2; attempt++ {
		if err := os.Mkdir(path, 0o700); err == nil {
			return startOwnership(path), nil
		} else if !os.IsExist(err) {
			return nil, err
		}
		if !reclaim(path, staleAfter) {
			return nil, fmt.Errorf("another operation is using this installation")
		}
	}
	return nil, fmt.Errorf("another operation is using this installation")
}

// reclaim removes an abandoned lock and reports whether it did.
func reclaim(path string, staleAfter time.Duration) bool {
	info, err := os.Stat(path)
	if err != nil {
		return false
	}
	if time.Since(info.ModTime()) < staleAfter {
		return false
	}
	if err := os.RemoveAll(path); err != nil {
		return false
	}
	return true
}

// startOwnership keeps the lock fresh and returns the release function.
func startOwnership(path string) func() {
	stop := make(chan struct{})
	go func() {
		ticker := time.NewTicker(Heartbeat)
		defer ticker.Stop()
		for {
			select {
			case <-stop:
				return
			case now := <-ticker.C:
				_ = os.Chtimes(path, now, now)
			}
		}
	}()
	return func() {
		close(stop)
		// Removing a directory can fail while a scanner still holds it. Retry
		// instead of leaving the user with "another operation" for the next
		// ninety seconds.
		for attempt := 0; attempt < UnlockAttempts; attempt++ {
			if err := os.RemoveAll(path); err == nil {
				return
			}
			time.Sleep(UnlockDelay)
		}
	}
}

// IsBusy reports whether a live lock exists, for tests and diagnostics.
func IsBusy(directory, key string) bool {
	_, err := os.Stat(filepath.Join(directory, key+".lock"))
	return err == nil || !errors.Is(err, os.ErrNotExist)
}
