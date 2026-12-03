// Package patch applies the closed set of length-preserving operations a
// profile may request. Nothing here can execute code.
package patch

import (
	"bytes"
	"encoding/hex"
	"fmt"

	"gravityunlocker/internal/profile"
)

// Apply rewrites data according to the operations. The length never changes.
func Apply(data []byte, ops []profile.Operation) ([]byte, error) {
	out := append([]byte(nil), data...)
	for _, op := range ops {
		switch op.Op {
		case "replaceEqualLength":
			if len(op.From) == 0 || len(op.From) != len(op.To) {
				return nil, fmt.Errorf("operation does not preserve length")
			}
			count := bytes.Count(out, []byte(op.From))
			if op.Occurrences != nil && count != *op.Occurrences {
				return nil, fmt.Errorf("literal occurs %d time(s); the profile expects %d", count, *op.Occurrences)
			}
			if count == 0 {
				return nil, fmt.Errorf("literal %q is absent; the build does not match the profile", op.From)
			}
			out = bytes.ReplaceAll(out, []byte(op.From), []byte(op.To))
		case "replaceAtOffset":
			if op.Offset == nil {
				return nil, fmt.Errorf("offset is missing")
			}
			expected, err := hex.DecodeString(op.Expected)
			if err != nil {
				return nil, fmt.Errorf("bad expected bytes: %w", err)
			}
			replacement, err := hex.DecodeString(op.Replacement)
			if err != nil {
				return nil, fmt.Errorf("bad replacement bytes: %w", err)
			}
			if len(expected) != len(replacement) {
				return nil, fmt.Errorf("offset operation does not preserve length")
			}
			start := *op.Offset
			if start < 0 || start+len(expected) > len(out) {
				return nil, fmt.Errorf("offset %d is out of range", start)
			}
			if !bytes.Equal(out[start:start+len(expected)], expected) {
				return nil, fmt.Errorf("bytes at offset %d do not match the profile", start)
			}
			copy(out[start:], replacement)
		case "setPosixPermissions":
			// Permission bits are a POSIX concept; on Windows this is a no-op.
		default:
			return nil, fmt.Errorf("unknown operation %q", op.Op)
		}
	}
	if len(out) != len(data) {
		return nil, fmt.Errorf("operations changed the file length")
	}
	return out, nil
}

// CountOccurrences reports how many times a literal appears.
func CountOccurrences(data []byte, literal string) int {
	if literal == "" {
		return 0
	}
	return bytes.Count(data, []byte(literal))
}
