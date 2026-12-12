#!/bin/zsh
# macOS companion checks, using native PDFKit and a temporary library.
set -eu
cd "$(dirname "$0")"/..
scratch=$(mktemp -d -t FolioChecks)
trap 'rm -rf -- "$scratch"' EXIT
compilerFlags=()
includes="$(xcode-select -p)/usr/include/swift"
if [[ -f "$includes/module.modulemap" && -f "$includes/bridging.modulemap" ]] && cmp -s <(grep -v '^//' "$includes/module.modulemap") <(grep -v '^//' "$includes/bridging.modulemap"); then
    touch "$scratch/empty"
    printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/empty"}]}' "$includes" "$scratch" > "$scratch/overlay.json"
    compilerFlags+=(-vfsoverlay "$scratch/overlay.json")
fi
xcrun --sdk macosx swiftc -I "$(xcrun --sdk macosx --show-sdk-path)/usr/include/libxml2" -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    "${compilerFlags[@]}" -module-cache-path "$scratch/modules" -parse-as-library -whole-module-optimization -D CHECKS \
    Shared/*.swift App/*.swift Widget/*.swift Share/Receiver.swift Tests/Checks.swift -o "$scratch/checks"
"$scratch/checks" "$@"
