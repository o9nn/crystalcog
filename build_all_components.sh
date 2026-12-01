#!/usr/bin/env bash
# Build every target declared in shard.yml, reporting all compiler failures.
# Usage: ./build_all_components.sh [--release]
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
cd "$root"
CRYSTAL=${CRYSTAL:-crystal}
SHARDS=${SHARDS:-shards}
export SHARDS_BIN_PATH=${BUILD_DIR:-bin}
BUILD_FLAGS=(--frozen --error-trace)
case "${1:-}" in
    '') ;;
    --release) BUILD_FLAGS+=(--release); echo "Building in RELEASE mode" ;;
    *) echo "Usage: $0 [--release]" >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then
    echo "Usage: $0 [--release]" >&2
    exit 2
fi

manifest=$(mktemp)
trap 'rm -f "$manifest"' EXIT
"$CRYSTAL" eval 'require "yaml"; YAML.parse(File.read("shard.yml"))["targets"].as_h.each_key { |name| puts name.as_s }' > "$manifest"
[ -s "$manifest" ] || { echo "No build targets in shard.yml" >&2; exit 1; }
while IFS= read -r target; do
    case "$target" in
        ''|*[!a-zA-Z0-9_-]*) echo "Invalid target name: $target" >&2; exit 1 ;;
    esac
done < "$manifest"
"$SHARDS" install --frozen
mkdir -p "$SHARDS_BIN_PATH"

BUILT=0
FAILED=0
while IFS= read -r target; do
    echo "Building $target..."
    # Do not let stale output conceal a failed or incomplete build.
    rm -f "$SHARDS_BIN_PATH/$target"
    if "$SHARDS" build "$target" "${BUILD_FLAGS[@]}"; then
        if [ -x "$SHARDS_BIN_PATH/$target" ]; then
            BUILT=$((BUILT + 1))
        else
            echo "Missing executable for declared target: $target" >&2
            FAILED=$((FAILED + 1))
        fi
    else
        echo "Build failed: $target" >&2
        FAILED=$((FAILED + 1))
    fi
done < "$manifest"

printf '\nBuild Summary\nBuilt successfully: %s\nFailed: %s\nTotal attempted: %s\n' "$BUILT" "$FAILED" "$((BUILT + FAILED))"
if [ "$FAILED" -ne 0 ]; then
    echo "Some components failed to build" >&2
    exit 1
fi
echo "All components built successfully!"
