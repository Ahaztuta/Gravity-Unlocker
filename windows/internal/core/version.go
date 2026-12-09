package core

import (
	"encoding/binary"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
)

// detectVersion finds the client version on Windows, where a production build
// ships no unpacked `resources\app` directory at all: the application lives in
// `app.asar`, and the version is inside it. Looking only at the old path left
// every modern installation reporting "unknown".
func detectVersion(root string) (string, string) {
	if version := versionFromPackageFile(filepath.Join(root, "resources", "app", "package.json")); version != "" {
		return version, version
	}
	if version := versionFromAsar(filepath.Join(root, "resources", "app.asar")); version != "" {
		return version, version
	}
	return "unknown", "unknown"
}

func versionFromPackageFile(path string) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return versionFromPackageJSON(data)
}

func versionFromPackageJSON(data []byte) string {
	var pkg struct {
		Version string `json:"version"`
	}
	if json.Unmarshal(data, &pkg) != nil {
		return ""
	}
	return pkg.Version
}

// Limits that keep a corrupt or hostile archive from turning into an allocation
// the machine cannot survive.
const (
	maxAsarHeader = 64 << 20
	maxAsarEntry  = 4 << 20
)

// versionFromAsar reads `package.json` out of an Electron asar archive.
//
// Layout: four little-endian uint32, then a JSON header of the fourth value's
// length, then the files. The header block ends at 8 + the second value, and
// every entry carries a byte offset and a size relative to that point.
func versionFromAsar(path string) string {
	file, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer file.Close()

	var head [16]byte
	if _, err := io.ReadFull(file, head[:]); err != nil {
		return ""
	}
	headerSize := int64(binary.LittleEndian.Uint32(head[4:8]))
	jsonSize := int64(binary.LittleEndian.Uint32(head[12:16]))
	if jsonSize <= 0 || jsonSize > maxAsarHeader || headerSize <= 0 || headerSize > maxAsarHeader {
		return ""
	}
	raw := make([]byte, jsonSize)
	if _, err := io.ReadFull(file, raw); err != nil {
		return ""
	}
	var header struct {
		Files map[string]struct {
			Size   int64  `json:"size"`
			Offset string `json:"offset"`
		} `json:"files"`
	}
	if json.Unmarshal(raw, &header) != nil {
		return ""
	}
	entry, ok := header.Files["package.json"]
	if !ok || entry.Size <= 0 || entry.Size > maxAsarEntry {
		return ""
	}
	offset := parseAsarOffset(entry.Offset)
	if offset < 0 {
		return ""
	}
	base := 8 + headerSize
	data := make([]byte, entry.Size)
	if _, err := file.ReadAt(data, base+offset); err != nil {
		return ""
	}
	return versionFromPackageJSON(data)
}

// parseAsarOffset converts the decimal string asar uses into a number. Negative
// or absurd values mean the archive is not what we think it is.
func parseAsarOffset(value string) int64 {
	if value == "" || len(value) > 18 {
		return -1
	}
	var out int64
	for _, r := range value {
		if r < '0' || r > '9' {
			return -1
		}
		out = out*10 + int64(r-'0')
	}
	return out
}
