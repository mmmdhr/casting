#!/usr/bin/env bash
# reproducible browser wasm bench build. the real tree is never edited.
# the build mode copies source, assets, serve_web.py, and build_web.sh
# into a work directory you choose under a temp folder, adds
# the bench hooks there, and builds the web output there.
#
# usage:
#   benchmarks/web/run.sh build WORKDIR
#   benchmarks/web/run.sh serve WORKDIR [PORT]
#
# build WORKDIR creates WORKDIR. it must not hold a source folder yet.
# serve WORKDIR [PORT] serves WORKDIR/build/web with the cross-origin
# isolation headers from serve_web.py. PORT defaults to $PORT or 8877.
# open the printed url in a cross-origin isolated browser, then run
# the driver in benchmarks/web/bench.js in the page. see
#
# prerequisites: odin, emscripten (emcc), and python3. build_web.sh
# finds emcc through EMSCRIPTEN_SDK_DIR, the path, or the package
# path. set EMSCRIPTEN_SDK_DIR to override its default.
set -eu
set -o pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)

usage() {
    echo "usage: $0 build WORKDIR | serve WORKDIR [PORT]" >&2
}

MODE="${1:-}"
case "$MODE" in
    build|serve) ;;
    *) usage; exit 2 ;;
esac

WORKDIR="${2:-}"
if [[ -z "$WORKDIR" ]]; then
    usage
    exit 2
fi
case "$WORKDIR" in
    /*) ;;
    *) WORKDIR="$REPO_ROOT/$WORKDIR" ;;
esac

if [[ "$MODE" == "build" ]]; then
    if [[ -e "$WORKDIR/source" ]]; then
        echo "error: $WORKDIR already holds a source folder. pick a fresh temp work directory." >&2
        exit 1
    fi
    mkdir -p "$WORKDIR"
    cp -a "$REPO_ROOT/source" "$WORKDIR/source"
    cp -a "$REPO_ROOT/assets" "$WORKDIR/assets"
    cp "$REPO_ROOT/serve_web.py" "$WORKDIR/serve_web.py"
    cp "$REPO_ROOT/build_web.sh" "$WORKDIR/build_web.sh"
    cp "$SCRIPT_DIR/instrument/bench_web.odin" "$WORKDIR/source/bench_web.odin"
    python3 "$SCRIPT_DIR/instrument.py" "$WORKDIR"
    (cd "$WORKDIR" && ./build_web.sh)
    PORT="${PORT:-8877}"
    echo "BENCH_TMP=$WORKDIR"
    echo "BENCH_URL=http://127.0.0.1:$PORT/"
    echo "next: $0 serve $WORKDIR $PORT"
else
    PORT="${3:-${PORT:-8877}}"
    if [[ ! -d "$WORKDIR/build/web" ]]; then
        echo "error: no web build at $WORKDIR/build/web. run the build mode first." >&2
        exit 1
    fi
    echo "BENCH_URL=http://127.0.0.1:$PORT/"
    exec python3 "$REPO_ROOT/serve_web.py" "$WORKDIR/build/web" "$PORT"
fi
