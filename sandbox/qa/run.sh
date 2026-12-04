#!/usr/bin/env bash
# Music Box · QA run: the app, both boxes and the server, on a server of their own.
#
#   sandbox/qa/run.sh up              fresh QA server + firmware simulator + Deno box in Docker
#   sandbox/qa/run.sh test [suite…]   contract, boxes, app (all three by default)
#   sandbox/qa/run.sh down            stop and remove all of it (logs stay in sandbox/qa/.state/logs)
#   sandbox/qa/run.sh all             up, test, down
#
# The QA server is a separate Supabase stack (project music-box-qa, API on
# 127.0.0.1:56321, database on 56322) built from this repo's supabase/
# folder, so the suites can claim, remove and break boxes freely. Your
# everyday stack (music-box on 54321) and its virtual box are not touched.
# Needs: supabase CLI, Docker, Deno, Flutter, g++ with libcurl, ArduinoJson 7.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
state="$here/.state"
project=music-box-qa
api_port=56321
db_port=56322
db=supabase_db_$project
network=supabase_network_$project
box=musicbox-qa-box          # container, image and volume (…-data) of the Deno box
box_port=19080
box_serial=MB-QA10
app_box_port=19091           # firmware simulator for the app test
app_box_serial=MB-QA21
arduinojson=${ARDUINOJSON:-$HOME/Arduino/libraries/ArduinoJson/src}

say() { printf '\n== %s\n' "$*"; }
need() { command -v "$1" >/dev/null || { echo "missing: $1 ($2)" >&2; exit 1; }; }
psql_qa() { docker exec -i "$db" psql -U postgres -v ON_ERROR_STOP=1 -tAq "$@"; }
register() { # serial…: as the factory would (claim code CLAIM-<suffix>)
  for s in "$@"; do
    psql_qa -c "insert into public.device_registry (serial, claim_code_hash) values ('$s', public.hash_secret('${s/MB-/CLAIM-}')) on conflict (serial) do nothing"
  done
}
wait_http() { # url seconds
  for _ in $(seq "$2"); do curl -fsS -m 2 -o /dev/null "$1" 2>/dev/null && return 0; sleep 1; done
  echo "no answer from $1" >&2
  return 1
}

# The project's supabase/ folder with its own name and ports. Studio, the mail
# catcher and analytics are left out; nothing in the suites uses them.
write_stack() {
  rm -rf "$state/supabase"
  mkdir -p "$state/supabase" "$state/logs"
  cp -r "$root/supabase/migrations" "$root/supabase/functions" "$root/supabase/seed.sql" "$state/supabase/"
  sed -e "s/^project_id = .*/project_id = \"$project\"/" \
    -e "/^\[api\]/,/^\[/ s/^port = .*/port = $api_port/" \
    -e "/^\[db\]/,/^\[/ s/^port = .*/port = $db_port/" \
    "$root/supabase/config.toml" >"$state/supabase/config.toml"
  cat >>"$state/supabase/config.toml" <<EOF

# --- sandbox/qa: a lean copy on its own ports ---
[studio]
enabled = false
port = 56323
[local_smtp]
enabled = false
port = 56324
[analytics]
enabled = false
port = 56327
[edge_runtime]
inspector_port = 56383
EOF
}

# The ESP32 firmware's box logic for this laptop (same build as
# sandbox/firmware/Makefile's build/box-sim, into .state so a simulator
# already running from sandbox/firmware/build is left alone).
build_sim() {
  local fw="$root/arduino/ESP32MusicBox" sim="$root/sandbox/firmware"
  [[ -f "$arduinojson/ArduinoJson.h" ]] || { echo "ArduinoJson 7 not found in $arduinojson (arduino-cli lib install ArduinoJson, or set ARDUINOJSON)" >&2; exit 1; }
  g++ -std=c++17 -O1 -g -Wall -Wextra -Wno-unused-parameter -I"$fw/src" -I"$arduinojson" -I"$sim" \
    "$sim/main.cpp" "$sim/host_hal.cpp" "$fw/src/core/box_core.cpp" -o "$state/box-sim.new" \
    $(pkg-config --libs libcurl) -lpthread
  mv -f "$state/box-sim.new" "$state/box-sim"
}

up() {
  need supabase "Supabase CLI"; need docker Docker; need deno Deno; need g++ "C++17 compiler"; need pkg-config pkg-config
  say "QA server ($project on 127.0.0.1:$api_port)"
  if docker ps -q --filter "name=^${db}\$" | grep -q .; then
    supabase stop --no-backup --workdir "$state" >/dev/null 2>&1 || supabase stop --no-backup --project-id "$project" >/dev/null
  fi
  write_stack
  supabase start --workdir "$state" >"$state/logs/supabase-start.log" 2>&1 || { tail -20 "$state/logs/supabase-start.log"; exit 1; }
  local key
  key=$(supabase status --workdir "$state" -o env 2>/dev/null | sed -n 's/^PUBLISHABLE_KEY="\(.*\)"$/\1/p')
  [[ -n "$key" ]] || key=$(supabase status --workdir "$state" -o env 2>/dev/null | sed -n 's/^ANON_KEY="\(.*\)"$/\1/p')
  cat >"$state/env" <<EOF
SUPABASE_URL=http://127.0.0.1:$api_port
SUPABASE_ANON_KEY=$key
DB_CONTAINER=$db
EOF
  cat >"$state/app.json" <<EOF
{
  "SUPABASE_URL": "http://127.0.0.1:$api_port",
  "SUPABASE_PUBLISHABLE_KEY": "$key",
  "BOX_SERVER_URL": "http://127.0.0.1:$api_port"
}
EOF
  register "$box_serial" "$app_box_serial"

  say "firmware simulator (.state/box-sim)"
  build_sim

  say "Deno virtual box in Docker ($box_serial on 127.0.0.1:$box_port)"
  docker build -q -t "$box" "$root/sandbox/box" >/dev/null
  docker rm -f "$box" >/dev/null 2>&1 || true
  docker volume rm "$box-data" >/dev/null 2>&1 || true
  docker run -d --name "$box" --network "$network" -p "127.0.0.1:$box_port:8080" -v "$box-data:/data" \
    -e SERIAL="$box_serial" -e CLAIM_CODE="CLAIM-${box_serial#MB-}" \
    -e CLOUD_URL="http://supabase_kong_$project:8000" \
    -e SYNC_INTERVAL_SECONDS=5 -e MESSAGE_LIFETIME_SECONDS=600 "$box" >/dev/null
  wait_http "http://127.0.0.1:$box_port/state" 30
  echo "ready: sandbox/qa/run.sh test"
}

# The app's own code (pairing, SupabaseBackend, realtime, the stores) against
# the QA server and one box: test/app_box_server_test.dart.
app_test() { # kind url serial
  flutter test --run-skipped --tags qa test/app_box_server_test.dart \
    --dart-define-from-file="$state/app.json" \
    --dart-define=BOX_KIND="$1" --dart-define=BOX_URL="$2" --dart-define=SERIAL="$3" --dart-define=DB_CONTAINER="$db"
}

test_() {
  [[ -f "$state/env" ]] || { echo "run sandbox/qa/run.sh up first" >&2; exit 1; }
  set -a; . "$state/env"; set +a
  export QA_STATE="$state"
  local suites=("$@") failed=0
  [[ ${#suites[@]} -gt 0 ]] || suites=(contract boxes app)
  cd "$root"
  for s in "${suites[@]}"; do
    case "$s" in
      contract | boxes)
        say "$s.ts"
        deno run -A "$here/$s.ts" 2>&1 | tee "$state/logs/$s.log" || failed=$((failed + 1))
        ;;
      app)
        say "app ↔ Deno box ↔ server"
        app_test deno "http://127.0.0.1:$box_port" "$box_serial" 2>&1 | tee "$state/logs/app-deno.log" || failed=$((failed + 1))
        say "app ↔ firmware ↔ server"
        mkdir -p "$state/boxes/app"
        rm -rf "${state:?}/boxes/app/"*
        PORT=$app_box_port HOST=127.0.0.1 DATA_DIR="$state/boxes/app" SERIAL=$app_box_serial CLAIM_CODE="CLAIM-${app_box_serial#MB-}" \
          CLOUD_URL="$SUPABASE_URL" SYNC_INTERVAL_SECONDS=5 AUTO_PLAY=0 "$state/box-sim" >"$state/logs/box-app.log" 2>&1 &
        local pid=$!
        wait_http "http://127.0.0.1:$app_box_port/state" 15
        app_test firmware "http://127.0.0.1:$app_box_port" "$app_box_serial" 2>&1 | tee "$state/logs/app-firmware.log" || failed=$((failed + 1))
        kill "$pid" 2>/dev/null || true
        ;;
      *) echo "unknown suite: $s (contract, boxes, app)" >&2; exit 2 ;;
    esac
  done
  say "$([[ $failed == 0 ]] && echo "all suites passed" || echo "$failed suite(s) failed") · logs in sandbox/qa/.state/logs"
  return "$failed"
}

down() {
  say "removing the QA server and boxes"
  docker rm -f "$box" >/dev/null 2>&1 || true
  docker volume rm "$box-data" >/dev/null 2>&1 || true
  docker rmi "$box" >/dev/null 2>&1 || true
  if [[ -d "$state/supabase" ]]; then
    supabase stop --no-backup --workdir "$state" >/dev/null 2>&1 || true
  else
    supabase stop --no-backup --project-id "$project" >/dev/null 2>&1 || true
  fi
  rm -rf "$state/supabase" "$state/boxes" "$state/box-sim" "$state/env" "$state/app.json"
  echo "done (logs kept in sandbox/qa/.state/logs)"
}

case "${1:-}" in
  up) up ;;
  test) shift; test_ "$@" ;;
  down) down ;;
  all)
    up
    rc=0
    test_ || rc=$?
    down
    exit "$rc"
    ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
