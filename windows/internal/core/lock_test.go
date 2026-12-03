package core

import (
	"path/filepath"
	"testing"
	"time"
)

func TestLockIsExclusive(t *testing.T) {
	dir := t.TempDir()
	unlock, err := AcquireLock(dir, "install", time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := AcquireLock(dir, "install", time.Hour); err == nil {
		t.Fatal("second lock must fail")
	}
	unlock()
	unlock2, err := AcquireLock(dir, "install", time.Hour)
	if err != nil {
		t.Fatalf("lock must be reusable: %v", err)
	}
	unlock2()
}

func TestStaleLockIsReclaimed(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "install.lock")
	if err := AcquireLockNoop(dir, "install"); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-2 * time.Hour)
	if err := chtimes(path, old); err != nil {
		t.Fatal(err)
	}
	unlock, err := AcquireLock(dir, "install", time.Minute)
	if err != nil {
		t.Fatalf("stale lock must be reclaimed: %v", err)
	}
	unlock()
}

// helpers kept in the test so the production API stays small
func AcquireLockNoop(dir, key string) error {
	unlock, err := AcquireLock(dir, key, time.Hour)
	if err != nil {
		return err
	}
	_ = unlock
	return nil
}

func chtimes(path string, when time.Time) error {
	return osChtimes(path, when)
}
