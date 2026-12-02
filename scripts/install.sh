#!/bin/sh
# Installs the Release build to ~/Applications/Amy.app, replacing an earlier copy.
# Run scripts/build.sh first. Quit Amy before installing.
set -eu

cd "$(dirname "$0")/.."

product="build/Amy.app"
target="$HOME/Applications/Amy.app"

if [ ! -d "$product" ]; then
    echo "No build at $product; run scripts/build.sh first." >&2
    exit 1
fi

if pgrep -x Amy >/dev/null 2>&1; then
    echo "Amy is running; quit it first." >&2
    exit 1
fi

mkdir -p "$HOME/Applications"
rm -rf "$target"
ditto "$product" "$target"

lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$lsregister" ]; then
    "$lsregister" -u "$product" >/dev/null 2>&1 || true
    "$lsregister" -f "$target" >/dev/null 2>&1 || true
fi

echo "Installed $target"
