#!/usr/bin/env bash
# Usage: build.sh [--cli-only | --test] [FPC flags...]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SRC_DIR="$ROOT_DIR/src"
BIN_DIR="$ROOT_DIR/bin"
C_DIR="$ROOT_DIR/../bzip2"

mkdir -p "$BIN_DIR"
BUILD_DIR="$(mktemp -d "$BIN_DIR/.build.XXXXXXXX")"
trap 'rm -rf -- "$BUILD_DIR"' EXIT
cd "$BUILD_DIR"

# Give FPC a fresh unit and object search path, even if an earlier build
# left compiled files next to the sources.
ln -s "$SRC_DIR"/*.pas "$SRC_DIR/pasbzip2.inc" .
programs=(bzip2)
run_tests=false
if [[ ${1:-} == --cli-only ]]; then
  shift
else
  # The sibling checkout generates bz_version.h at configure time. Generate
  # it here from the same project version, ignoring stale in-tree headers.
  version="$(awk '$1 == "VERSION" {print $2; exit}' "$C_DIR/CMakeLists.txt")"
  if [[ $version != 1.1.0 ]]; then
    echo "Expected bzip2 1.1.0 in $C_DIR, found $version" >&2
    exit 1
  fi
  echo "Building C reference $version from $C_DIR"
  cp "$C_DIR"/{blocksort,bzlib,compress,crctable,decompress,huffman,randtable}.c .
  cp "$C_DIR"/{bzlib,bzlib_private}.h .
  sed "s/@BZ_VERSION@/$version/" "$C_DIR/bz_version.h.in" > bz_version.h
  gcc -O2 -c *.c
  ar rcs libpasbzip2_ref.a *.o

  ln -s "$SRC_DIR"/tests/*.pas .
  test_sources=(Test*.pas)
  tests=("${test_sources[@]%.pas}")
  programs+=("${tests[@]}")
  if [[ ${1:-} == --test ]]; then
    shift
    run_tests=true
  else
    programs+=(Benchmark)
  fi
fi

for flag in "$@"; do
  if [[ ${flag,,} == -davx2 ]]; then
    if "$run_tests" && ! grep -qw avx2 /proc/cpuinfo; then
      echo "AVX2 support is required to run this build" >&2
      exit 1
    fi
    echo "Assembling x86-64 routines for AVX2"
    for name in pasbzip2generatemtf pasbzip2maingtu; do
      as -o "$name.o" "$SRC_DIR/$name.s"
    done
    break
  fi
done

for name in "${programs[@]}"; do
  fpc -O3 "$@" -Fl. "$name.pas"
done

mv "${programs[@]}" "$BIN_DIR/"
ln -sfn bzip2 "$BIN_DIR/bunzip2"
ln -sfn bzip2 "$BIN_DIR/bzcat"
echo "Build complete in $BIN_DIR"

if "$run_tests"; then
  cd "$ROOT_DIR"
  status=0
  for name in "${tests[@]}"; do
    echo "Running $name"
    "$BIN_DIR/$name" || status=1
  done
  python3 src/tests/test_cli.py -v || status=1
  exit "$status"
fi
