#!/usr/bin/env bash
# reproducible native renderer bench. the real tree is never edited.
# this script copies source and assets into a temp directory, adds the
# bench harness there, adds one publish hook line there, builds in
# release mode there, and runs the bench there.
#
# usage:
#   benchmarks/renderer/run.sh [warmups=N] [runs=N] [poll_us=N] [quick=1]
#
# defaults in bench_harness.odin: warmups=2 runs=10 poll_us=50 quick=0.
# quick=1 runs the 400x400 size only. a smoke run is:
#   warmups=1 runs=2 quick=1
#
# env:
#   LOG=path        log file. default is bench.log in the temp copy.
#                   a relative path is taken from the repo root.
#   KEEP_TMP=1      keep the temp copy after the run.
#   AFFINITY=0-3    run under taskset with this cpu list. unset by
#                   default. the worker count still comes from the os
#                   cpu count, so pinning to a subset can oversubscribe.
#   TIMEOUT=900     wall time limit in seconds for the bench binary.
set -eu
set -o pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)

LOG="${LOG:-}"
if [[ -n "$LOG" && "$LOG" != /* ]]; then
    LOG="$REPO_ROOT/$LOG"
fi

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/casting-renderer-bench.XXXXXX")
cleanup() {
    if [[ "${KEEP_TMP:-0}" != "1" ]]; then
        rm -rf "$TMP_DIR"
    else
        echo "kept temp copy: $TMP_DIR"
    fi
}
trap cleanup EXIT

mkdir -p "$TMP_DIR/build/release/assets"
cp -a "$REPO_ROOT/source" "$TMP_DIR/source"
cp -a "$REPO_ROOT/assets" "$TMP_DIR/assets"
cp "$SCRIPT_DIR/harness/bench_harness.odin" "$TMP_DIR/source/bench_harness.odin"
mkdir -p "$TMP_DIR/source/main_bench"
cp "$SCRIPT_DIR/harness/main_bench/main_bench.odin" "$TMP_DIR/source/main_bench/main_bench.odin"
python3 "$SCRIPT_DIR/instrument.py" "$TMP_DIR"

if [[ -z "$LOG" ]]; then
    LOG="$TMP_DIR/bench.log"
fi
mkdir -p "$(dirname "$LOG")"

{
    echo "=== casting renderer bench run ==="
    echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "host=$(hostname)"
    echo "uname=$(uname -a)"
    echo "odin=$(odin version 2>&1)"
    echo "nproc=$(nproc)"
    echo "loadavg_before=$(cat /proc/loadavg)"
    echo "args=$*"
    echo "affinity=${AFFINITY:-unset}"
    echo "git_head=$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "git_dirty_lines=$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null | wc -l)"
    echo "--- build ---"
    echo "build_cmd=(cd temp-copy && odin build source/main_bench -out:build/release/game_bench.bin -strict-style -vet -no-bounds-check -o:speed)"
    echo "note=vsync flag is not removed. the harness never draws, so no frame waits on vsync."
    echo "--- source hashes (temp copy, instrumented) ---"
    sha256sum "$TMP_DIR/source/renderer.odin" "$TMP_DIR/source/bench_harness.odin" "$TMP_DIR/source/main_bench/main_bench.odin" || true
} > "$LOG"

echo "--- build output ---" | tee -a "$LOG"
(cd "$TMP_DIR" && odin build source/main_bench -out:build/release/game_bench.bin -strict-style -vet -no-bounds-check -o:speed) 2>&1 | tee -a "$LOG"
cp -a "$REPO_ROOT/assets/." "$TMP_DIR/build/release/assets/"
echo "build_ok bin=build/release/game_bench.bin assets=build/release/assets" | tee -a "$LOG"

PREFIX=()
if [[ -n "${AFFINITY:-}" ]] && command -v taskset >/dev/null 2>&1; then
    PREFIX+=(taskset -c "$AFFINITY")
fi
if command -v xvfb-run >/dev/null 2>&1; then
    PREFIX+=(xvfb-run -a -s "-screen 0 1400x900x24")
fi

echo "--- run ---" | tee -a "$LOG"
set +e
(cd "$TMP_DIR/build/release" && timeout "${TIMEOUT:-900}" "${PREFIX[@]}" ./game_bench.bin "$@" 2>&1) | tee -a "$LOG"
BENCH_EXIT=${PIPESTATUS[0]}
set -e

{
    echo "loadavg_after=$(cat /proc/loadavg)"
    echo "exit_code=$BENCH_EXIT"
} | tee -a "$LOG"

python3 "$SCRIPT_DIR/summarize.py" "$LOG" 2>&1 | tee -a "$LOG"

if [[ "$BENCH_EXIT" -ne 0 ]]; then
    echo "bench binary failed with exit code $BENCH_EXIT" >&2
    exit "$BENCH_EXIT"
fi
echo "done log=$LOG"
