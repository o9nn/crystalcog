#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/project" "$tmp/mock-bin"
cp "$root/Makefile" "$root/shard.yml" "$root/build_all_components.sh" "$tmp/project/"
export FIXTURE_LOG="$tmp/invocations.log"
cat > "$tmp/mock-bin/crystal" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf 'crystal %s\n' "$*" >> "$FIXTURE_LOG"
case "$1" in
    eval)
        if [ "${FAIL_EVAL:-0}" = 1 ]; then echo 'fixture manifest failure' >&2; exit 45; fi
        awk '/^targets:/{f=1;next}/^scripts:/{f=0}f && /^  [a-zA-Z0-9_-]+:/{sub(/:$/, "", $1);print $1}' shard.yml
        ;;
    spec)
        if [ "${FAIL_SPEC:-0}" = 1 ]; then echo 'fixture spec failure' >&2; exit 43; fi
        ;;
    docs)
        if [ "${FAIL_DOCS:-0}" = 1 ]; then echo 'fixture docs failure' >&2; exit 44; fi
        ;;
    *) echo "Unexpected Crystal invocation: $*" >&2; exit 99 ;;
esac
SH
cat > "$tmp/mock-bin/shards" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf 'shards %s output=%s\n' "$*" "${SHARDS_BIN_PATH:-bin}" >> "$FIXTURE_LOG"
case "$1" in
    install)
        if [ "${FAIL_INSTALL:-0}" = 1 ]; then echo 'fixture dependency failure' >&2; exit 42; fi
        ;;
    build)
        shift
        targets=()
        for arg in "$@"; do
            case "$arg" in --*) ;; *) targets+=("$arg") ;; esac
        done
        if [ "${#targets[@]}" -eq 0 ]; then
            while IFS= read -r target; do targets+=("$target"); done < <(
                awk '/^targets:/{f=1;next}/^scripts:/{f=0}f && /^  [a-zA-Z0-9_-]+:/{sub(/:$/, "", $1);print $1}' shard.yml
            )
        fi
        mkdir -p "${SHARDS_BIN_PATH:-bin}"
        for target in "${targets[@]}"; do
            printf 'attempt %s\n' "$target" >> "$FIXTURE_LOG"
            if [ "$target" = "${FAIL_TARGET:-}" ]; then echo "fixture compiler failure: $target" >&2; exit 41; fi
            if [ "$target" = "${OMIT_TARGET:-}" ]; then continue; fi
            printf '#!/bin/sh\nexit 0\n' > "${SHARDS_BIN_PATH:-bin}/$target"
            chmod +x "${SHARDS_BIN_PATH:-bin}/$target"
        done
        ;;
    *) echo "Unexpected shards invocation: $*" >&2; exit 99 ;;
esac
SH
chmod +x "$tmp/mock-bin/"*
export PATH="$tmp/mock-bin:$PATH"
export MAKEFLAGS=
cd "$tmp/project"

reset_log() { : > "$FIXTURE_LOG"; }
run_make() { make --no-print-directory "$@"; }
run_builder() { bash ./build_all_components.sh "$@"; }
expect_failure() {
    local message=$1
    shift
    if "$@" > "$tmp/result.log" 2>&1; then
        cat "$tmp/result.log"
        echo "Incorrectly accepted failure: $message" >&2
        exit 1
    fi
    grep -Fq "$message" "$tmp/result.log"
}
assert_all_attempted() {
    local expected actual
    expected=$(awk '/^targets:/{f=1;next}/^scripts:/{f=0}f && /^  [a-zA-Z0-9_-]+:/{n++}END{print n}' shard.yml)
    actual=$(grep -c '^attempt ' "$FIXTURE_LOG")
    [ "$actual" -eq "$expected" ]
    grep -qx 'attempt cogshell' "$FIXTURE_LOG"
    grep -qx 'attempt aphrodite_jax_server' "$FIXTURE_LOG"
    grep -qx 'attempt genetic_programming' "$FIXTURE_LOG"
}

reset_log
run_make build > "$tmp/result.log"
assert_all_attempted
grep -q 'shards install --frozen' "$FIXTURE_LOG"
grep -q 'shards build --frozen --error-trace --release' "$FIXTURE_LOG"
reset_log
run_make BUILD_TYPE=Debug BUILD_DIR=custom build > "$tmp/result.log"
grep -q -- '--debug' "$FIXTURE_LOG"
! grep -q -- '--release' "$FIXTURE_LOG"
[ -x custom/cogshell ]
FAIL_INSTALL=1 expect_failure 'fixture dependency failure' run_make build
FAIL_TARGET=cogshell expect_failure 'fixture compiler failure: cogshell' run_make build

reset_log
run_make core > "$tmp/result.log"
[ "$(grep -c '^attempt ' "$FIXTURE_LOG")" -eq 6 ]
grep -qx 'attempt cogutil_bin' "$FIXTURE_LOG"
! grep -q 'link-grammar' "$FIXTURE_LOG"
reset_log
run_make build-cogutil build-cogshell > "$tmp/result.log"
grep -qx 'attempt cogutil_bin' "$FIXTURE_LOG"
grep -qx 'attempt cogshell' "$FIXTURE_LOG"
FAIL_TARGET=cogshell expect_failure 'fixture compiler failure: cogshell' run_make build-cogshell

reset_log
run_make test test-atomspace doc > "$tmp/result.log"
grep -qx 'crystal spec --error-trace' "$FIXTURE_LOG"
grep -qx 'crystal spec --error-trace spec/atomspace' "$FIXTURE_LOG"
grep -qx 'crystal docs --error-trace --output=docs/api' "$FIXTURE_LOG"
! grep -q 'shards build' "$FIXTURE_LOG"
FAIL_SPEC=1 expect_failure 'fixture spec failure' run_make test
FAIL_SPEC=1 expect_failure 'fixture spec failure' run_make test-atomspace
FAIL_DOCS=1 expect_failure 'fixture docs failure' run_make doc
reset_log
FAIL_SPEC=1 run_make SKIP_TESTS=true test test-atomspace > "$tmp/result.log"
! grep -q 'crystal spec' "$FIXTURE_LOG"

reset_log
run_make DESTDIR="$tmp/stage" INSTALL_PREFIX=/usr install > "$tmp/result.log"
[ -x "$tmp/stage/usr/bin/cogshell" ]
[ -x "$tmp/stage/usr/bin/aphrodite_jax_server" ]
[ "$(find "$tmp/stage/usr/bin" -type f | wc -l)" -eq "$(grep -c '^attempt ' "$FIXTURE_LOG")" ]
FAIL_EVAL=1 expect_failure 'fixture manifest failure' run_make DESTDIR="$tmp/failed-stage" install
[ ! -d "$tmp/failed-stage" ]
run_make DESTDIR="$tmp/component-stage" INSTALL_PREFIX=/usr install-cogutil > "$tmp/result.log"
[ -x "$tmp/component-stage/usr/bin/cogutil_bin" ]
FAIL_TARGET=cogutil_bin expect_failure 'fixture compiler failure: cogutil_bin' run_make install-cogutil
run_make SKIP_INSTALL=true DESTDIR="$tmp/skipped-stage" install install-cogutil > "$tmp/result.log"
[ ! -d "$tmp/skipped-stage" ]

reset_log
run_builder > "$tmp/result.log"
assert_all_attempted
grep -q 'Failed: 0' "$tmp/result.log"
reset_log
FAIL_TARGET=crystalcog expect_failure 'fixture compiler failure: crystalcog' run_builder
assert_all_attempted
grep -q 'Failed: 1' "$tmp/result.log"
reset_log
FAIL_TARGET=cogshell expect_failure 'fixture compiler failure: cogshell' run_builder --release
assert_all_attempted
grep -q -- '--release' "$FIXTURE_LOG"
# An old executable must not conceal missing output from a nominally successful build.
reset_log
OMIT_TARGET=cogshell expect_failure 'Missing executable for declared target: cogshell' run_builder
assert_all_attempted
FAIL_INSTALL=1 expect_failure 'fixture dependency failure' run_builder
FAIL_EVAL=1 expect_failure 'fixture manifest failure' run_builder
expect_failure 'Usage:' run_builder --invalid
printf 'Crystal build entrypoint regressions passed (Makefile and every shard target).\n'
