#!/bin/sh
# Builds all targets with warnings as errors and runs the AmyCore unit tests.
set -eu

cd "$(dirname "$0")/.."

extra_flags=""
if [ ! -w "${HOME:-/nonexistent}/Library" ]; then
    export TMPDIR="${TMPDIR:-/tmp}"
    export CLANG_MODULE_CACHE_PATH="/tmp/amy-clang-module-cache"
    export SWIFT_MODULE_CACHE_PATH="/tmp/amy-swift-module-cache"
    extra_flags="--disable-sandbox"
fi

echo "== Building all targets (warnings as errors)"
if [ -n "$extra_flags" ]; then
    swift build $extra_flags -Xswiftc -warnings-as-errors -Xswiftc -module-cache-path -Xswiftc /tmp/amy-swift-module-cache
else
    swift build -Xswiftc -warnings-as-errors
fi

echo "== Running AmyCoreTests"
if [ -n "$extra_flags" ]; then
    swift test $extra_flags -Xswiftc -warnings-as-errors -Xswiftc -module-cache-path -Xswiftc /tmp/amy-swift-module-cache
else
    swift test -Xswiftc -warnings-as-errors
fi

echo "All tests passed."
