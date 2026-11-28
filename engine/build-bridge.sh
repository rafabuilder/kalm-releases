#!/bin/zsh
# Builds one mautrix bridge for Apple silicon, without libolm (goolm).
#
#   scripts/engine/build-bridge.sh whatsapp v0.2611.0 [out-dir]
#
# Names: whatsapp telegram signal gmessages meta instagram linkedin slack twitter.
# meta (Facebook, Messenger) and instagram are two binaries from mautrix/meta.
# signal also builds libsignal, which needs Rust, protoc and cmake.
# Writes the binary and the bridge's source (AGPL-3.0: the source travels with
# the binary) to out-dir, and prints "<sha256>  <binary>".
set -euo pipefail

NAME=$1
TAG=$2
OUT=${3:-$PWD/build/engine}
case $NAME in
  meta) REPO=meta; BINARY=mautrix-meta ;;
  instagram) REPO=meta; BINARY=mautrix-instagram ;;
  whatsapp|telegram|signal|gmessages|linkedin|slack|twitter) REPO=$NAME; BINARY=mautrix-$NAME ;;
  *) echo "Unknown bridge: $NAME" >&2; exit 1 ;;
esac
SRC=$(mktemp -d)/$REPO
mkdir -p "$OUT"
BIN="$OUT/mautrix-$NAME-$TAG-darwin-arm64"

git clone --quiet --depth 1 --branch "$TAG" "https://github.com/mautrix/$REPO" "$SRC"
git -C "$SRC" archive --format=tar.gz --prefix="mautrix-$REPO-$TAG/" -o "$OUT/mautrix-$NAME-$TAG-source.tar.gz" HEAD
cd "$SRC"
if [[ $REPO == signal ]]; then
  ./build-rust.sh >&2
  cp -f pkg/libsignalgo/libsignal/target/release/libsignal_ffi.a .
  export LIBRARY_PATH=$SRC
fi
BINARY_NAME=$BINARY go tool maubuild -tags goolm -o "$BIN" >&2

strip "$BIN"
codesign --force --sign - "$BIN"
cd / && rm -rf "${SRC:h}"
shasum -a 256 "$BIN"
