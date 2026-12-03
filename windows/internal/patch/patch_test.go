package patch

import (
	"bytes"
	"testing"

	"gravityunlocker/internal/profile"
)

func n(v int) *int { return &v }

func TestReplaceEqualLength(t *testing.T) {
	data := []byte("gate=ineligible;proxy=https_proxy;")
	out, err := Apply(data, []profile.Operation{
		{Op: "replaceEqualLength", From: "ineligible", To: "inexigible", Occurrences: n(1)},
		{Op: "replaceEqualLength", From: "https_proxy", To: "AG_LS_PROXY", Occurrences: n(1)},
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(out) != len(data) {
		t.Fatalf("length changed: %d -> %d", len(data), len(out))
	}
	if !bytes.Contains(out, []byte("inexigible")) || !bytes.Contains(out, []byte("AG_LS_PROXY")) {
		t.Fatalf("replacement missing: %s", out)
	}
}

func TestWrongOccurrenceCount(t *testing.T) {
	data := []byte("ineligible ineligible")
	if _, err := Apply(data, []profile.Operation{{Op: "replaceEqualLength", From: "ineligible", To: "inexigible", Occurrences: n(1)}}); err == nil {
		t.Fatal("expected an error")
	}
}

func TestAbsentLiteral(t *testing.T) {
	if _, err := Apply([]byte("nothing here"), []profile.Operation{{Op: "replaceEqualLength", From: "ineligible", To: "inexigible"}}); err == nil {
		t.Fatal("expected an error")
	}
}

func TestOffsetOperation(t *testing.T) {
	data := []byte{0x01, 0x02, 0x03, 0x04}
	out, err := Apply(data, []profile.Operation{{Op: "replaceAtOffset", Offset: n(1), Expected: "0203", Replacement: "aabb"}})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(out, []byte{0x01, 0xaa, 0xbb, 0x04}) {
		t.Fatalf("unexpected bytes: %x", out)
	}
	if _, err := Apply(data, []profile.Operation{{Op: "replaceAtOffset", Offset: n(1), Expected: "ffff", Replacement: "aabb"}}); err == nil {
		t.Fatal("expected mismatch error")
	}
}

func TestUnknownOperation(t *testing.T) {
	if _, err := Apply([]byte("x"), []profile.Operation{{Op: "runShell"}}); err == nil {
		t.Fatal("expected an error")
	}
}

func TestCountOccurrences(t *testing.T) {
	if got := CountOccurrences([]byte("a a a"), "a"); got != 3 {
		t.Fatalf("got %d", got)
	}
}
