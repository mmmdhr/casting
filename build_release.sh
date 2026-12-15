#!/usr/bin/env bash
set -eu

# create an optimized release build.

OUT_DIR="build/release"
mkdir -p "$OUT_DIR"

# build the vendored raylib-gizmo c source into the pic archive that source/gizmo.odin links.
mkdir -p thirdparty/raylib-gizmo/build
cc -c -O2 -fPIC -Ithirdparty/raylib-gizmo/include -Ithirdparty/raylib-gizmo/src thirdparty/raylib-gizmo/src/raygizmo.c -o thirdparty/raylib-gizmo/build/raygizmo.o
ar rcs thirdparty/raylib-gizmo/libraygizmo.a thirdparty/raylib-gizmo/build/raygizmo.o
odin build source/main_release -out:$OUT_DIR/game_release.bin -strict-style -vet -no-bounds-check -define:RAYLIB_SHARED=true -o:speed
cp -R assets $OUT_DIR
echo "Release build created in $OUT_DIR"
