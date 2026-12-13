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
DL_DIR="${SS_DL_CACHE_DIR:-$SRC_DIR/_downloads}"
ART_DIR="$ROOT_DIR/pkg/artifacts/$OS_NAME"
INC_DIR="$ART_DIR/headers"
LIB_DIR="$ART_DIR/libraries"

mkdir -p "$SRC_DIR" "$DL_DIR" "$INC_DIR" "$LIB_DIR"

JOBS="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"

LUAJIT_VERSION="${SS_LUAJIT_VERSION:-v2.1.1741730670}"
LUAJIT_URL="${SS_LUAJIT_URL:-https://github.com/LuaJIT/LuaJIT/archive/refs/tags/${LUAJIT_VERSION}.tar.gz}"

LIBYAML_VERSION="${SS_LIBYAML_VERSION:-0.2.5}"
LIBYAML_URL="${SS_LIBYAML_URL:-https://github.com/yaml/libyaml/releases/download/${LIBYAML_VERSION}/yaml-${LIBYAML_VERSION}.tar.gz}"

ARGPARSE_VERSION="${SS_ARGPARSE_VERSION:-1.1.0}"
ARGPARSE_URL="${SS_ARGPARSE_URL:-https://github.com/mpeterv/argparse/archive/refs/tags/${ARGPARSE_VERSION}.tar.gz}"

download_and_extract() {
  local url="$1"
  local tarball="$2"
  local dest_dir="$3"
  local marker_file="$4"

  if [ -f "$marker_file" ]; then
    return 0
  fi

  rm -rf "$dest_dir"
  mkdir -p "$dest_dir"
  curl -fsSL --retry 3 --retry-delay 2 "$url" -o "$tarball"
  tar -xzf "$tarball" -C "$dest_dir" --strip-components=1
}

# --- 1. LuaJIT (static libluajit.a) ---
LUAJIT_DIR="$SRC_DIR/LuaJIT"
LUAJIT_TAR="$DL_DIR/luajit-${LUAJIT_VERSION}.tar.gz"
download_and_extract "$LUAJIT_URL" "$LUAJIT_TAR" "$LUAJIT_DIR" "$LUAJIT_DIR/src/luajit.h"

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
LIBYAML_TAR="$DL_DIR/yaml-${LIBYAML_VERSION}.tar.gz"
download_and_extract "$LIBYAML_URL" "$LIBYAML_TAR" "$LIBYAML_DIR" "$LIBYAML_DIR/CMakeLists.txt"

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
ARGPARSE_TAR="$DL_DIR/argparse-${ARGPARSE_VERSION}.tar.gz"
download_and_extract "$ARGPARSE_URL" "$ARGPARSE_TAR" "$ARGPARSE_DIR" "$ARGPARSE_DIR/argparse.h"

CC_BIN="${CC:-cc}"
"$CC_BIN" -O2 -fPIC -I"$ARGPARSE_DIR" -c "$ARGPARSE_DIR/argparse.c" -o "$ARGPARSE_DIR/argparse.o"
ar rcs "$LIB_DIR/libargparse.a" "$ARGPARSE_DIR/argparse.o"
cp -f "$ARGPARSE_DIR/argparse.h" "$INC_DIR/argparse.h"
mkdir -p "$ROOT_DIR/argparse"
cp -f "$ARGPARSE_DIR/argparse.c" "$ARGPARSE_DIR/argparse.h" "$ROOT_DIR/argparse/"

echo "Staged static libraries in $LIB_DIR:"
ls -la "$LIB_DIR"