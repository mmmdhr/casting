#!/usr/bin/env bash
set -eu

# the emscripten sdk dir is optional. set EMSCRIPTEN_SDK_DIR to override
# it. the script sources the sdk env file if it exists. it then accepts
# emcc from the path, or from the arch package path on this machine.
EMSCRIPTEN_SDK_DIR="${EMSCRIPTEN_SDK_DIR:-$HOME/repos/emsdk}"
if [[ -f "$EMSCRIPTEN_SDK_DIR/emsdk_env.sh" ]]; then
	. "$EMSCRIPTEN_SDK_DIR/emsdk_env.sh"
fi
export EMSDK_QUIET=1
if ! command -v emcc >/dev/null 2>&1 && [[ -x /usr/lib/emscripten/emcc ]]; then
	export PATH="/usr/lib/emscripten:$PATH"
fi
if ! command -v emcc >/dev/null 2>&1; then
	echo "error: emcc not found. install emscripten or set EMSCRIPTEN_SDK_DIR." >&2
	exit 1
fi

OUT_DIR="build/web"
mkdir -p "$OUT_DIR"

ODIN_PATH=$(odin root)

# set RAYLIB_WEB_A to use an explicit raylib wasm archive. without it,
# the script uses the archive in the odin install. some packages ship
# only the git lfs pointer file there. for that case the script gets
# the real file once into the cache and checks its recorded hash. it
# never edits the odin install.
RAYLIB_WEB_A_FILE="${RAYLIB_WEB_A:-$ODIN_PATH/vendor/raylib/wasm/libraylib.web.a}"
if head -c 80 "$RAYLIB_WEB_A_FILE" 2>/dev/null | grep -q "git-lfs"; then
	expected_sha=$(sed -n 's/^oid sha256://p' "$RAYLIB_WEB_A_FILE")
	cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/casting"
	cached_file="$cache_dir/libraylib.web.a"
	mkdir -p "$cache_dir"
	if [[ ! -f "$cached_file" ]]; then
		odin_commit=$(odin version | sed -n 's/.*:\([0-9a-f][0-9a-f]*\)$/\1/p')
		echo "fetching libraylib.web.a for odin $odin_commit"
		curl -L --fail -o "$cached_file.tmp" \
			"https://media.githubusercontent.com/media/odin-lang/Odin/$odin_commit/vendor/raylib/wasm/libraylib.web.a"
		mv "$cached_file.tmp" "$cached_file"
	fi
	actual_sha=$(sha256sum "$cached_file" | awk '{print $1}')
	if [[ "$actual_sha" != "$expected_sha" ]]; then
		echo "error: cached libraylib.web.a hash is $actual_sha, expected $expected_sha." >&2
		echo "delete $cached_file or set RAYLIB_WEB_A to a correct file." >&2
		exit 1
	fi
	RAYLIB_WEB_A_FILE="$cached_file"
fi

# note: raylib_wasm_lib=env.o selects an internal wasm object file.
# see <odin>/vendor/raylib/raylib.odin for the use of raylib_wasm_lib.
#
# the emcc call receives the actual raylib library file.
# the library ends up in env.o.
#
# raygui has an equivalent option: -define:RAYGUI_WASM_LIB=env.o.
#
# the atomics target feature is required to link shared memory. the
# renderer uses real pthreads on the web. the pool lives in odin, in
# pthread pool size uses the same bound as the renderer, so the
# browser workers are reused.
# the pre-js gives pthread workers the odin_env import functions that
# odin.js gives only to the page. workers instantiate the transferred
# module and never run main_start.
#
# -o:speed matters here. without it this build ran unoptimized, so
# the renderer hot loops (mesh intersection in particular) ran at
# interpreter-like speed in wasm. the release desktop build
# already uses -o:speed. bounds checks stay on for this build.
odin build source/main_web -target:js_wasm32 -target-features:atomics -build-mode:obj -define:RAYLIB_WASM_LIB=env.o -define:RAYGUI_WASM_LIB=env.o -vet -strict-style -o:speed -out:$OUT_DIR/game.wasm.o

cp $ODIN_PATH/core/sys/wasm/js/odin.js $OUT_DIR

# the emscripten SDL3 port (3.4.2) has no dialog backend, so the
# file picker dialog is compiled from the vendored block in
# source/main_web/sdl_emscripten_dialog.c. it adapts the
# emscripten dialog from unreleased SDL main and provides the
# real SDL_ShowOpenFileDialog symbol. the port lib provides
# SDL_Init, SDL_PumpEvents, and SDL_GetError for the same
# events-only backend that the native build uses.
emcc -c source/main_web/sdl_emscripten_dialog.c -o $OUT_DIR/sdl_emscripten_dialog.o -sUSE_SDL=3 -pthread

# the object links before the raylib archive. all raylib symbols resolve against that archive.
# the library needs no SDL symbols. no extra SDL flag is needed for this file.
emcc -c thirdparty/raylib-gizmo/src/raygizmo.c -o $OUT_DIR/raygizmo.o -Ithirdparty/raylib-gizmo/include -Ithirdparty/raylib-gizmo/src -pthread

files="$OUT_DIR/game.wasm.o $OUT_DIR/sdl_emscripten_dialog.o $OUT_DIR/raygizmo.o $RAYLIB_WEB_A_FILE ${ODIN_PATH}/vendor/raylib/wasm/libraygui.a"

# index_template.html contains the javascript code that calls the procedures in
# source/main_web/main_web.odin.
#
# the memory settings match the confirmed variant. the initial memory
# is 256 mib so the preload data fits without a failed first grow.
# growable arraybuffers stay off on purpose. the =2 mode needs a
# resizable buffer in every browser, and the workers do not start
# with it in firefox. the pthreads-mem-growth warning is a speed
# note for js code. it is not a correctness problem.
#
# the stack gets 4 mib because the scene decoder needs a frame of
# about 400 kib: the scene struct is 31336 bytes on wasm32 and the
# decoder zeroes it in its prologue. the default emscripten stack
# is only 64 kib, so the decoder ran past the stack and trapped.
emcc_flags=(
	-sUSE_GLFW=3
	-sUSE_SDL=3
	-sWARN_ON_UNDEFINED_SYMBOLS=0
	-sASSERTIONS
	-pthread
	"-sPTHREAD_POOL_SIZE=Math.max(1,Math.min(16,((navigator.hardwareConcurrency||2)-1)))"
	-sALLOW_MEMORY_GROWTH=1
	-sINITIAL_MEMORY=268435456
	"-sSTACK_SIZE=4194304"
	--shell-file source/main_web/index_template.html
	--preload-file assets
	--pre-js source/main_web/web_worker_pre.js
)

# for debug work, add -g to emcc. -g gives a better error call stack in chrome.
emcc -o $OUT_DIR/index.html $files "${emcc_flags[@]}"

rm $OUT_DIR/game.wasm.o $OUT_DIR/raygizmo.o $OUT_DIR/sdl_emscripten_dialog.o

echo "Web build created in ${OUT_DIR}"
