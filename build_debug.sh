#!/usr/bin/env bash
set -eu

# create a build that is similar to a release build. this build permits debug work.
# this build has no hot reload and no separate game library.

OUT_DIR="build/debug"
mkdir -p "$OUT_DIR"
# build the vendored raylib-gizmo c source into the pic archive that source/gizmo.odin links.
mkdir -p thirdparty/raylib-gizmo/build
cc -c -O2 -fPIC -Ithirdparty/raylib-gizmo/include -Ithirdparty/raylib-gizmo/src thirdparty/raylib-gizmo/src/raygizmo.c -o thirdparty/raylib-gizmo/build/raygizmo.o
ar rcs thirdparty/raylib-gizmo/libraygizmo.a thirdparty/raylib-gizmo/build/raygizmo.o
odin build source/main_release -out:$OUT_DIR/game_debug.bin -strict-style -vet -debug -define:RAYLIB_SHARED=true
cp -R assets $OUT_DIR
echo "Debug build created in $OUT_DIR"