#!/usr/bin/env bash
set -eu

# out_dir holds all files except the executable.
# the executable stays in the project root directory.
# the executable then sees the assets directory. no copy is necessary.
OUT_DIR=build/hot_reload
EXE=game_hot_reload.bin

mkdir -p $OUT_DIR

# build the vendored raylib-gizmo c source into the pic archive that source/gizmo.odin links.
# the hot reload game builds as a shared library. the archive objects must be pic for that link.
mkdir -p thirdparty/raylib-gizmo/build
cc -c -O2 -fPIC -Ithirdparty/raylib-gizmo/include -Ithirdparty/raylib-gizmo/src thirdparty/raylib-gizmo/src/raygizmo.c -o thirdparty/raylib-gizmo/build/raygizmo.o
ar rcs thirdparty/raylib-gizmo/libraygizmo.a thirdparty/raylib-gizmo/build/raygizmo.o

# the odin root command prints the directory of the odin compiler.
ROOT=$(odin root)

# select the dynamic library extension for the platform. also copy the linux shared libraries.
case $(uname) in
"Darwin")
    DLL_EXT=".dylib"
    EXTRA_LINKER_FLAGS="-Wl,-rpath $ROOT/vendor/raylib/macos"
    ;;
*)
    DLL_EXT=".so"
    EXTRA_LINKER_FLAGS="-Wl,-rpath=/usr/lib/odin/vendor/raylib/linux"

    # copy the linux libraries into the project automatically.
    if [ ! -d "$OUT_DIR/linux" ]; then
        mkdir -p $OUT_DIR/linux
        cp -r $ROOT/vendor/raylib/linux/libraylib*.so* $OUT_DIR/linux
    fi
    ;;
esac

# build the game. the game library goes into $OUT_DIR.
# the executable stays in the root directory.
echo "Building game$DLL_EXT"
odin build source -extra-linker-flags:"$EXTRA_LINKER_FLAGS" -define:RAYLIB_SHARED=true -build-mode:dll -out:$OUT_DIR/game_tmp$DLL_EXT -strict-style -vet -debug

# use a temporary file on linux. the compiler first writes an empty game.so.
# the game can load game.so before the compiler finishes the file.
mv $OUT_DIR/game_tmp$DLL_EXT $OUT_DIR/game$DLL_EXT

# if the executable already runs, do not build and start the executable.
# flag -f matches the full name. the full name includes .bin.
if pgrep -f $EXE > /dev/null; then
    echo "Hot reloading..."
    exit 0
fi

echo "Building $EXE"
odin build source/main_hot_reload -out:$EXE -strict-style -vet -debug

if [ $# -ge 1 ] && [ $1 == "run" ]; then
    echo "Running $EXE"
    ./$EXE &
fi
