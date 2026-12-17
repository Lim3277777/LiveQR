#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sed "s/^@main struct LiveQRApp/struct LiveQRApp/" App.swift > "$dir/App.swift"
xcrun swiftc -target "$(uname -m)-apple-macos14.0" -parse-as-library \
  Appearance.swift Core.swift CaoLiaoAccount.swift Domestic.swift DomesticRemoval.swift Publish.swift PosterCapture.swift PosterUpdate.swift "$dir/App.swift" Tests/Native.swift -o "$dir/check"
"$dir/check"
