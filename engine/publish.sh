#!/bin/zsh
# Publishes built binaries in kalm-releases and records them in engine.json,
# the list of tested versions Kalm installs from.
#
#   RELEASES_DIR=<kalm-releases checkout> scripts/engine/publish.sh \
#       engine v2.1.0 <binary> whatsapp v0.2611.0 <binary> ...
#
# Each binary goes up with its "-source.tar.gz" twin to the GitHub release
# engine-<UTC date>. engine.json is then committed and pushed, which updates
# https://rafabuilder.github.io/kalm-releases/engine.json.
set -euo pipefail

REPO=rafabuilder/kalm-releases
: ${RELEASES_DIR:?set RELEASES_DIR to a kalm-releases checkout}
MANIFEST="$RELEASES_DIR/engine.json"
[[ -f $MANIFEST ]] || echo '{"engine":null,"bridges":{}}' > "$MANIFEST"
(( $# > 0 && $# % 3 == 0 )) || { echo "usage: publish.sh <name> <tag> <binary> ..." >&2; exit 1; }

DAY=$(date -u +%Y-%m-%d)
RELEASE=engine-$DAY
gh release view "$RELEASE" -R "$REPO" >/dev/null 2>&1 || gh release create "$RELEASE" -R "$REPO" \
  --title "Engine $DAY" --latest=false \
  --notes "Kalm's chat engine, built for Apple silicon: tuwunel (Apache-2.0, https://github.com/matrix-construct/tuwunel) and the mautrix bridges (AGPL-3.0, https://github.com/mautrix), unmodified, built with -tags goolm. Each binary's source is the -source.tar.gz next to it (Signal also uses libsignal at the commit its source pins: https://github.com/signalapp/libsignal)."

NAMES=()
while (( $# >= 3 )); do
  name=$1 tag=$2 bin=$3; shift 3
  src=${bin%-darwin-arm64}-source.tar.gz
  [[ -f $src ]] || { echo "Missing source archive: $src" >&2; exit 1; }
  gh release upload "$RELEASE" "$bin" "$src" -R "$REPO" --clobber
  entry=$(jq -n --arg v "$tag" --arg u "https://github.com/$REPO/releases/download/$RELEASE/${bin:t}" \
    --arg s "$(shasum -a 256 "$bin" | cut -d' ' -f1)" '{version: $v, url: $u, sha256: $s}')
  if [[ $name == engine ]]; then
    jq --argjson e "$entry" '.engine = $e' "$MANIFEST" > "$MANIFEST.new"
  else
    jq --arg n "$name" --argjson e "$entry" '.bridges[$n] = $e' "$MANIFEST" > "$MANIFEST.new"
  fi
  mv "$MANIFEST.new" "$MANIFEST"
  NAMES+="$name $tag"
done

git -C "$RELEASES_DIR" add engine.json
git -C "$RELEASES_DIR" commit --quiet -m "Engine: ${(j:, :)NAMES}"
git -C "$RELEASES_DIR" push --quiet
echo "Published: ${(j:, :)NAMES}"
