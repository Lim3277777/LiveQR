#!/bin/zsh
set -eu
cd "${0:A:h}"
dest="${1:-$PWD/build/活码台.app}"
dest="${dest:A}"
if [[ "$(uname -m)" != arm64 ]]; then
  echo "需要 Apple Silicon Mac。" >&2
  exit 1
fi
mkdir -p "$dest/Contents/"{MacOS,Resources}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
resources="$dest/Contents/Resources"
# Icon Composer assets require full Xcode 26 or later.
sdk=$(xcrun --sdk macosx --show-sdk-version)
if xcrun --find actool >/dev/null 2>&1 && (( ${sdk%%.*} >= 26 )); then
  xcrun actool --compile "$resources" --platform macosx --target-device mac \
    --minimum-deployment-target 14.0 --app-icon LiveQR --warnings --errors \
    --output-partial-info-plist "$tmp/icons.plist" Resources/LiveQR.icon
  rm -f "$resources/MonoIcon.icns"
else
  rm -f "$resources/Assets.car" "$resources/LiveQR.icns"
  mkdir "$tmp/AppIcon.iconset"
  for size in 16 32 128 256 512; do
   for scale in 1 2; do
    suffix=""; if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    sips -z "$((size*scale))" "$((size*scale))" Resources/MonoIcon.png --out "$tmp/AppIcon.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
   done
  done
  iconutil -c icns "$tmp/AppIcon.iconset" -o "$resources/MonoIcon.icns"
fi
swiftc -parse-as-library -O -target arm64-apple-macos14.0 Appearance.swift Core.swift Publish.swift PosterCapture.swift PosterUpdate.swift CaoLiaoAccount.swift DomesticRemoval.swift Domestic.swift App.swift -o "$dest/Contents/MacOS/LiveQR"
cp Resources/MonoIcon.png "$dest/Contents/Resources/Brand.png"
cp Resources/{publish.mjs,update-poster.js} "$dest/Contents/Resources/"
for language in zh-Hans en ja ko es fr de; do
  ditto "Resources/$language.lproj" "$dest/Contents/Resources/$language.lproj"
done
ditto Resources/Web "$dest/Contents/Resources/Web"
runtime="$tmp/publisher-runtime"
mkdir "$runtime"
cp Publisher/package{,-lock}.json "$runtime/"
node_bin="$(command -v node)"
"$node_bin" -e 'const [major,minor]=process.versions.node.split(".").map(Number);if(process.arch!=="arm64"||major<22||(major===22&&minor<12))process.exit(1)'
if [[ -n "${NPM_CLI:-}" ]]; then
  "$node_bin" "$NPM_CLI" ci --prefix "$runtime" --omit=dev --no-audit --no-fund
else
  npm ci --prefix "$runtime" --omit=dev --no-audit --no-fund
fi
cp -L "$node_bin" "$runtime/node"
node_license="${NODE_LICENSE:-}"
for candidate in "${node_bin:A:h:h}/LICENSE" "${node_bin:A:h:h}/share/doc/node/LICENSE"; do
  if [[ -z "$node_license" && -f "$candidate" ]]; then node_license="$candidate"; fi
done
if [[ -n "$node_license" ]]; then
  cp "$node_license" "$runtime/LICENSE-node"
else
  curl -fsSL --retry 2 "https://raw.githubusercontent.com/nodejs/node/$("$node_bin" -p process.version)/LICENSE" -o "$runtime/LICENSE-node"
fi
"$runtime/node" "$runtime/node_modules/wrangler/wrangler-dist/cli.js" --version
ditto "$runtime" "$dest/Contents/Resources/publisher-runtime"
ditto licenses "$dest/Contents/Resources/licenses"
cp LICENSE NOTICE "$dest/Contents/Resources/"
cat > "$dest/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.liveqr.mac</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleDisplayName</key><string>活码台</string>
<key>CFBundleName</key><string>活码台</string>
<key>CFBundleExecutable</key><string>LiveQR</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>二维码图片</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.image</string></array>
</dict></array>
<key>CFBundleIconFile</key><string>MonoIcon</string>
<key>CFBundleShortVersionString</key><string>1.9.0</string>
<key>CFBundleVersion</key><string>19</string>
<key>NSDownloadsFolderUsageDescription</key><string>识别下载的草料固定二维码，关联到对应的草稿。</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Independent Mac client. Includes xxnuo/serverless-qrcode-hub (Apache-2.0).</string>
</dict></plist>
PLIST
if [[ -f "$tmp/icons.plist" ]]; then
  /usr/libexec/PlistBuddy -c 'Delete :CFBundleIconFile' -c "Merge '$tmp/icons.plist'" "$dest/Contents/Info.plist"
fi
plutil -lint "$dest/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$dest"
/usr/bin/codesign --verify --strict "$dest"
