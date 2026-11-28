#!/bin/zsh
# Builds, checks and publishes what has a newer upstream release than
# engine.json. Run daily by kalm-releases' Engine workflow, or by hand.
#
#   scripts/engine/update.sh                    # the engine and every bridge
#   scripts/engine/update.sh engine whatsapp    # only these
#
# RELEASES_DIR: a kalm-releases checkout (cloned when unset).
# SKIP_PUBLISH=1 builds and checks without publishing.
#
# A bridge is published only after it passed smoke.sh against the engine, and
# the engine only after it passed with every bridge. A failure skips that one
# and makes the run exit non-zero, so the workflow shows it.
set -euo pipefail

HERE=${0:A:h}
REPO=rafabuilder/kalm-releases
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
if [[ -z ${RELEASES_DIR:-} ]]; then
  RELEASES_DIR=$OUT/kalm-releases
  gh repo clone "$REPO" "$RELEASES_DIR" -- --quiet
fi
export RELEASES_DIR
MANIFEST="$RELEASES_DIR/engine.json"
[[ -f $MANIFEST ]] || echo '{"engine":null,"bridges":{}}' > "$MANIFEST"

ALL=(engine whatsapp telegram signal gmessages meta instagram linkedin slack twitter)
NAMES=(${@:-$ALL})
FAILED=()

upstream() {
  case $1 in
    engine) echo matrix-construct/tuwunel ;;
    meta|instagram) echo mautrix/meta ;;
    *) echo "mautrix/$1" ;;
  esac
}
published() {
  if [[ $1 == engine ]]; then jq -r '.engine.version // ""' "$MANIFEST"
  else jq -r --arg n "$1" '.bridges[$n].version // ""' "$MANIFEST"; fi
}
# Downloads a published binary and refuses it if its hash differs.
fetch() { # name -> path
  local entry file
  if [[ $1 == engine ]]; then entry=$(jq -c .engine "$MANIFEST")
  else entry=$(jq -c --arg n "$1" '.bridges[$n]' "$MANIFEST"); fi
  file="$OUT/published-$1"
  curl -sfL -o "$file" "$(jq -r .url <<<"$entry")"
  [[ $(shasum -a 256 "$file" | cut -d' ' -f1) == $(jq -r .sha256 <<<"$entry") ]] || { echo "Hash mismatch: $1" >&2; return 1; }
  chmod +x "$file"
  echo "$file"
}

# 1. Build what changed.
typeset -A TAG BIN
for n in $NAMES; do
  latest=$(gh api "repos/$(upstream $n)/releases/latest" --jq .tag_name)
  [[ $latest == $(published $n) ]] && { echo "$n: $latest is published"; continue; }
  echo "$n: building $latest"
  if [[ $n == engine ]]; then line=$("$HERE/build-engine.sh" "$latest" "$OUT") || { FAILED+=$n; continue; }
  else line=$("$HERE/build-bridge.sh" "$n" "$latest" "$OUT") || { FAILED+=$n; continue; }; fi
  TAG[$n]=$latest
  BIN[$n]=${line##* }
done
(( ${#TAG} > 0 )) || { echo "Nothing new."; (( ${#FAILED} == 0 )); exit; }

# Build failures stay failures whatever the checks below decide.
BUILD_FAILED=($FAILED)

# 2. Check. The engine is the new build or the published one.
ENGINE=${BIN[engine]:-}
[[ -n $ENGINE ]] || ENGINE=$(fetch engine)
PUBLISH=()
typeset -A PASSED
for n in ${(k)TAG}; do
  [[ $n == engine ]] && continue
  if "$HERE/smoke.sh" "$ENGINE" "$n=${BIN[$n]}"; then PASSED[$n]=${BIN[$n]}; PUBLISH+=($n ${TAG[$n]} ${BIN[$n]})
  else FAILED+=$n; fi
done
if [[ -n ${BIN[engine]:-} ]]; then
  # A new engine has to work with every bridge Kalm may run.
  # Two runs, since one bridge can't be registered twice: the published versions (what a Mac
  # keeps when its own update of a bridge is skipped or rolled back), then the new builds.
  published=()
  for b in $(jq -r '.bridges | keys[]' "$MANIFEST"); do published+="$b=$(fetch $b)"; done
  built=()
  for b in ${(k)PASSED}; do built+="$b=${PASSED[$b]}"; done
  if (( ${#published} + ${#built} > 0 )) \
     && { (( ${#published} == 0 )) || "$HERE/smoke.sh" "$ENGINE" $published; } \
     && { (( ${#built} == 0 )) || "$HERE/smoke.sh" "$ENGINE" $built; }; then PUBLISH+=(engine ${TAG[engine]} ${BIN[engine]})
  else
    # The new engine stays out, so every new bridge is judged again against the engine
    # engine.json keeps: one that failed only because of the new engine can still go out.
    FAILED=($BUILD_FAILED engine)
    kept=()
    if [[ -n $(jq -r '.engine.url // empty' "$MANIFEST") ]]; then
      published_engine=$(fetch engine)
      for b in ${(k)TAG}; do
        [[ $b == engine ]] && continue
        if "$HERE/smoke.sh" "$published_engine" "$b=${BIN[$b]}"; then kept+=($b ${TAG[$b]} ${BIN[$b]}); else FAILED+=$b; fi
      done
    else
      for b in ${(k)TAG}; do [[ $b == engine ]] || FAILED+=$b; done
    fi
    PUBLISH=($kept)
  fi
fi

# 3. Publish what passed.
if (( ${#PUBLISH} > 0 )); then
  if [[ -n ${SKIP_PUBLISH:-} ]]; then echo "Would publish: $PUBLISH"
  else "$HERE/publish.sh" $PUBLISH; fi
fi
(( ${#FAILED} == 0 )) || { echo "Failed: $FAILED" >&2; exit 1; }
