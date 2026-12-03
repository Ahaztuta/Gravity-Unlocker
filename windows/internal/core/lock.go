package core

import (
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// AcquireLock takes an exclusive lock for one installation.
//
// A directory is used because mkdir is atomic on every platform this code
// targets, and a lock left behind by a crash is reclaimed after staleAfter.
func AcquireLock(directory, key string, staleAfter time.Duration) (func(), error) {
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return nil, err
	}
	path := filepath.Join(directory, key+".lock")
	if err := os.Mkdir(path, 0o700); err == nil {
		return func() { _ = os.Remove(path) }, nil
	} else if !os.IsExist(err) {
		return nil, err
	}
	info, err := os.Stat(path)
	if err == nil && time.Since(info.ModTime()) > staleAfter {
		_ = os.RemoveAll(path)
		if err := os.Mkdir(path, 0o700); err == nil {
			return func() { _ = os.Remove(path) }, nil
		}
	}
	return nil, fmt.Errorf("another operation is using this installation")
}
