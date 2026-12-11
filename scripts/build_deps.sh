#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UNAME_S="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$UNAME_S" in
  linux*)  OS_NAME="linux" ;;
  darwin*) OS_NAME="macos" ;;
  *)       echo "Unsupported POSIX OS: $UNAME_S" >&2; exit 1 ;;
esac

SRC_DIR="$ROOT_DIR/pkg/src/$OS_NAME"
ART_DIR="$ROOT_DIR/pkg/artifacts/$OS_NAME"
INC_DIR="$ART_DIR/include"
LIB_DIR="$ART_DIR/libraries"

mkdir -p "$SRC_DIR" "$INC_DIR" "$LIB_DIR"

JOBS="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"

# --- 1. LuaJIT (static libluajit.a) ---
LUAJIT_DIR="$SRC_DIR/LuaJIT"
if [ ! -d "$LUAJIT_DIR/.git" ]; then
  rm -rf "$LUAJIT_DIR"
  git clone --depth 1 https://github.com/LuaJIT/LuaJIT.git "$LUAJIT_DIR"
fi

if [ "$OS_NAME" = "macos" ] && [ -z "${MACOSX_DEPLOYMENT_TARGET:-}" ]; then
  export MACOSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion | awk -F. '{print $1"."$2}')"
fi

make -C "$LUAJIT_DIR/src" -j"$JOBS" BUILDMODE=static
cp -f "$LUAJIT_DIR/src/libluajit.a" "$LIB_DIR/libluajit.a"
cp -f "$LUAJIT_DIR/src/lua.h" \
      "$LUAJIT_DIR/src/lualib.h" \
      "$LUAJIT_DIR/src/lauxlib.h" \
      "$LUAJIT_DIR/src/luaconf.h" \
      "$LUAJIT_DIR/src/luajit.h" \
      "$INC_DIR/"

# --- 2. libyaml (static libyaml.a) ---
LIBYAML_DIR="$SRC_DIR/libyaml"
if [ ! -d "$LIBYAML_DIR/.git" ]; then
  rm -rf "$LIBYAML_DIR"
  git clone --depth 1 https://github.com/yaml/libyaml.git "$LIBYAML_DIR"
fi

cmake -S "$LIBYAML_DIR" -B "$LIBYAML_DIR/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_TESTING=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build "$LIBYAML_DIR/build" --config Release -j"$JOBS"

YAML_LIB="$(find "$LIBYAML_DIR/build" -maxdepth 3 -name 'libyaml*.a' | head -n 1)"
if [ -z "$YAML_LIB" ]; then
  echo "Failed to locate compiled libyaml static archive" >&2
  exit 1
fi
cp -f "$YAML_LIB" "$LIB_DIR/libyaml.a"
cp -f "$LIBYAML_DIR/include/yaml.h" "$INC_DIR/yaml.h"

# --- 3. argparse (static libargparse.a) ---
ARGPARSE_DIR="$SRC_DIR/argparse"
if [ ! -d "$ARGPARSE_DIR/.git" ]; then
  rm -rf "$ARGPARSE_DIR"
  git clone --depth 1 https://github.com/cofyc/argparse.git "$ARGPARSE_DIR"
fi

CC_BIN="${CC:-cc}"
"$CC_BIN" -O2 -fPIC -I"$ARGPARSE_DIR" -c "$ARGPARSE_DIR/argparse.c" -o "$ARGPARSE_DIR/argparse.o"
ar rcs "$LIB_DIR/libargparse.a" "$ARGPARSE_DIR/argparse.o"
cp -f "$ARGPARSE_DIR/argparse.h" "$INC_DIR/argparse.h"
mkdir -p "$ROOT_DIR/argparse"
cp -f "$ARGPARSE_DIR/argparse.c" "$ARGPARSE_DIR/argparse.h" "$ROOT_DIR/argparse/"

echo "Staged static libraries in $LIB_DIR:"
ls -la "$LIB_DIR"