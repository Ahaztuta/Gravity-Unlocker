#!/bin/bash
# Cross-compiles the Windows CLI from macOS or Linux. Tests run on the host.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -n "${GO:-}" ]]; then
    :
elif command -v go >/dev/null 2>&1; then
    GO=go
elif [[ -x "$HOME/tools/go/bin/go" ]]; then
    GO="$HOME/tools/go/bin/go"
else
    echo "Go is not installed. Install it from https://go.dev/dl/" >&2
    exit 1
fi
mkdir -p dist/windows

"$GO" vet ./...
"$GO" test ./...

for arch in amd64 arm64; do
    GOOS=windows GOARCH="$arch" "$GO" build -trimpath -ldflags "-s -w" \
        -o "dist/windows/gravity-windows-$arch.exe" ./cmd/gravity
done

cp ../Sources/GravityCore/Resources/Profiles/*.json dist/windows/ 2>/dev/null || true
( cd dist/windows && shasum -a 256 *.exe > SHA256SUMS )
cat dist/windows/SHA256SUMS
