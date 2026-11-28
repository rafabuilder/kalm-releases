#!/bin/zsh
# Checks that an engine and its bridges work together before they are published.
#
#   scripts/engine/smoke.sh <tuwunel binary> whatsapp=<binary> telegram=<binary> ...
#
# Starts tuwunel with a throwaway config, registers and starts each bridge with
# the same minimal config Kalm writes (the bridge fills in the rest itself),
# then expects for every bridge: the appservice ping to pass, and the
# provisioning API to list at least one login flow. Exits non-zero otherwise.
set -euo pipefail

ENGINE=$1; shift
WORK=$(mktemp -d)
PIDS=()
cleanup() { for p in $PIDS; do kill $p 2>/dev/null || true; done; wait 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

HS_PORT=18600
USER_ID="@smoke:kalm.localhost"
SECRET=$(openssl rand -hex 16)
mkdir -p "$WORK/db" "$WORK/appservices"

fail() { echo "FAIL: $*" >&2; [[ -n "${LOG:-}" && -f "$LOG" ]] && tail -20 "$LOG" >&2; exit 1; }
wait_for() { # url seconds
  for _ in $(seq 1 $(( $2 * 2 ))); do curl -sf -o /dev/null "$1" && return 0; sleep 0.5; done
  return 1
}

# 1. Register every bridge, so the engine loads them on its first start.
i=0
for pair in "$@"; do
  name=${pair%%=*}; bin=${pair#*=}
  dir="$WORK/$name"; mkdir -p "$dir"
  port=$(( 29400 + i )); i=$(( i + 1 ))
  cat > "$dir/config.yaml" <<YAML
homeserver:
  address: http://127.0.0.1:$HS_PORT
  domain: kalm.localhost
  software: standard
appservice:
  address: http://127.0.0.1:$port
  hostname: 127.0.0.1
  port: $port
database:
  type: sqlite3-fk-wal
  uri: file:$dir/bridge.db?_txlock=immediate
bridge:
  permissions:
    "$USER_ID": admin
matrix:
  federate_rooms: false
encryption:
  allow: false
provisioning:
  shared_secret: $SECRET
YAML
  # Telegram refuses to start without an app's api_id/api_hash; listing the login flows
  # doesn't reach Telegram, so placeholders do here.
  [[ $name == telegram ]] && printf 'network:\n  api_id: 1\n  api_hash: smoke\n' >> "$dir/config.yaml"
  (cd "$dir" && "$bin" -c config.yaml -g -r registration.yaml >/dev/null) || fail "$name could not write its registration"
  cp "$dir/registration.yaml" "$WORK/appservices/$name.yaml"
done

# 2. The engine.
cat > "$WORK/tuwunel.toml" <<TOML
[global]
server_name = "kalm.localhost"
database_path = "$WORK/db"
appservice_dir = "$WORK/appservices"

[global.http.listen]
address = ["127.0.0.1"]
port = $HS_PORT

[global.federation]
enable = false

[global.registration]
enable = false
shared_secret = "$(openssl rand -hex 16)"
displayname_suffix = ""

[global.configuration]
error_on_unknown_opts = true
TOML
LOG="$WORK/engine.log"
"$ENGINE" -c "$WORK/tuwunel.toml" >"$LOG" 2>&1 &
PIDS+=$!
wait_for "http://127.0.0.1:$HS_PORT/_matrix/client/versions" 60 || fail "the engine did not start"
echo "engine: up"

# 3. Each bridge.
i=0
for pair in "$@"; do
  name=${pair%%=*}; bin=${pair#*=}
  dir="$WORK/$name"
  port=$(( 29400 + i )); i=$(( i + 1 ))
  LOG="$dir/bridge.log"
  (cd "$dir" && exec "$bin" -c config.yaml) >"$LOG" 2>&1 &
  PIDS+=$!
  wait_for "http://127.0.0.1:$port/_matrix/mau/ready" 60 || fail "$name did not become ready"

  as_token=$(awk '/^as_token:/ {print $2}' "$dir/registration.yaml")
  # The appservice id is the bridge's own ("facebook" for meta), not Kalm's name for it.
  as_id=$(awk '/^id:/ {print $2}' "$dir/registration.yaml")
  curl -sf -X POST -H "Authorization: Bearer $as_token" -H "Content-Type: application/json" \
    -d '{"transaction_id":"smoke"}' \
    "http://127.0.0.1:$HS_PORT/_matrix/client/v1/appservice/$as_id/ping" >/dev/null \
    || fail "$name: the appservice ping failed"

  flows=$(curl -sf -H "Authorization: Bearer $SECRET" \
    "http://127.0.0.1:$port/_matrix/provision/v3/login/flows?user_id=$USER_ID" \
    | jq '.flows | length') || fail "$name: no answer from provisioning"
  (( flows > 0 )) || fail "$name: no login flows"
  echo "$name: ok ($flows login flows)"
done
