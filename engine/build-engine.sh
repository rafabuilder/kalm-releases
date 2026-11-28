#!/bin/zsh
# Builds the tuwunel Matrix server for Apple silicon.
#
#   scripts/engine/build-engine.sh v2.1.0 [out-dir]
#
# Writes the binary and its source (Apache-2.0 asks for the licence to travel
# with it) to out-dir, and prints "<sha256>  <binary>". Needs Rust 1.97.1 (`rustup toolchain install 1.97.1`).
set -euo pipefail

TAG=$1
OUT=${2:-$PWD/build/engine}
SRC=$(mktemp -d)/tuwunel
mkdir -p "$OUT"

git clone --quiet --depth 1 --branch "$TAG" https://github.com/matrix-construct/tuwunel "$SRC"
git -C "$SRC" archive --format=tar.gz --prefix="tuwunel-$TAG/" -o "$OUT/tuwunel-$TAG-source.tar.gz" HEAD
(cd "$SRC" && cargo +1.97.1 build --release --locked >&2)

BIN="$OUT/tuwunel-$TAG-darwin-arm64"
cp "$SRC/target/release/tuwunel" "$BIN"
# strip drops the linker's ad-hoc signature, and Apple silicon runs no unsigned code.
strip "$BIN"
codesign --force --sign - "$BIN"
rm -rf "${SRC:h}"
shasum -a 256 "$BIN"
