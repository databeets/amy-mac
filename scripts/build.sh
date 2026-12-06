#!/bin/sh
# Builds Amy.app (Release) into build/Amy.app from the SwiftPM package.
set -eu

cd "$(dirname "$0")/.."
repo_root="$(pwd -P)"
repo_logical="$(pwd -L)"

set -- -c release -Xswiftc -warnings-as-errors
if [ ! -w "${HOME:-/nonexistent}/Library" ]; then
    export TMPDIR="${TMPDIR:-/tmp}"
    export CLANG_MODULE_CACHE_PATH="/tmp/amy-clang-module-cache"
    export SWIFT_MODULE_CACHE_PATH="/tmp/amy-swift-module-cache"
    set -- "$@" --disable-sandbox -Xswiftc -module-cache-path -Xswiftc /tmp/amy-swift-module-cache
fi

# Remap workspace and home paths in debug/file metadata so release builds never leak local paths.
# Swift uses first-match-wins for prefix maps; Clang uses last-match-wins.
swift_maps="$repo_root=/src"
clang_maps=""
if [ "$repo_logical" != "$repo_root" ]; then
    swift_maps="$swift_maps
$repo_logical=/src"
fi
if [ -n "${HOME:-}" ] && [ "$HOME" != "$repo_root" ]; then
    home_real="$(cd "$HOME" 2>/dev/null && pwd -P || printf '%s' "$HOME")"
    swift_maps="$swift_maps
$home_real=/home"
    clang_maps="$home_real=/home"
    if [ "$home_real" != "$HOME" ]; then
        swift_maps="$swift_maps
$HOME=/home"
        clang_maps="$HOME=/home
$clang_maps"
    fi
fi
if [ "$repo_logical" != "$repo_root" ]; then
    clang_maps="${clang_maps:+$clang_maps
}$repo_logical=/src"
fi
clang_maps="${clang_maps:+$clang_maps
}$repo_root=/src"

old_ifs="$IFS"
IFS='
'
set -f
for map in $swift_maps; do
    set -- "$@" \
        -Xswiftc -file-prefix-map -Xswiftc "$map" \
        -Xswiftc -debug-prefix-map -Xswiftc "$map" \
        -Xswiftc -coverage-prefix-map -Xswiftc "$map"
done
for map in $clang_maps; do
    set -- "$@" \
        -Xcc "-ffile-prefix-map=$map" \
        -Xcc "-fdebug-prefix-map=$map"
done
set +f
IFS="$old_ifs"

echo "== Building Amy (Release)"
swift build "$@"
bin_dir="$(swift build "$@" --show-bin-path)"

binary="$bin_dir/Amy"
if [ ! -x "$binary" ]; then
    echo "Error: compiled binary not found at $binary" >&2
    exit 1
fi

app_dir="build/Amy.app"
contents_dir="$app_dir/Contents"
macos_dir="$contents_dir/MacOS"
resources_dir="$contents_dir/Resources"

rm -rf "$app_dir"
mkdir -p "$macos_dir" "$resources_dir"

cp "$binary" "$macos_dir/Amy"
chmod +x "$macos_dir/Amy"
if command -v strip >/dev/null 2>&1; then
    strip -x "$macos_dir/Amy"
fi
printf 'APPL????' > "$contents_dir/PkgInfo"

cp "Resources/Amy-light.icns" "$resources_dir/AppIcon.icns"
cp "Resources/Amy-light.icns" "$resources_dir/Amy-light.icns"
cp "Resources/Amy-dark.icns" "$resources_dir/Amy-dark.icns"
cp "Resources/avatar-512-light.png" "$resources_dir/avatar-512-light.png"
cp "Resources/avatar-512-dark.png" "$resources_dir/avatar-512-dark.png"
cp "Resources/menubar.svg" "$resources_dir/menubar.svg"
cp "Resources/menubar-18.png" "$resources_dir/menubar-18.png"
cp "Resources/menubar-36@2x.png" "$resources_dir/menubar-36@2x.png"

cat > "$contents_dir/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Amy</string>
  <key>CFBundleExecutable</key>
  <string>Amy</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>xyz.databeets.amy.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Amy</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.3.0</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>CFBundleURLName</key>
      <string>xyz.databeets.amy.mac</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>amy</string>
      </array>
    </dict>
  </array>
  <key>CFBundleVersion</key>
  <string>3</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <false/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSExceptionDomains</key>
    <dict>
      <key>127.0.0.1</key>
      <dict>
        <key>NSExceptionAllowsInsecureHTTPLoads</key>
        <true/>
      </dict>
      <key>localhost</key>
      <dict>
        <key>NSExceptionAllowsInsecureHTTPLoads</key>
        <true/>
      </dict>
    </dict>
  </dict>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Dmitry Kachaev. MIT License.</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
    echo "== Ad-hoc signing $app_dir"
    if codesign --force --deep --sign - "$app_dir" 2>/dev/null; then
        codesign --verify --strict "$app_dir" 2>/dev/null || true
        echo "Signed $app_dir (ad-hoc)"
    else
        echo "Warning: ad-hoc codesign could not complete in this environment; continuing unsigned." >&2
    fi
fi

echo "Built $app_dir"
