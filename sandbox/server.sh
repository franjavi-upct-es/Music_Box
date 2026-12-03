#!/usr/bin/env bash
# Music Box · the laptop as the server.
#
# Runs Supabase (Postgres, Auth, Storage, Realtime, Edge Functions) and the
# virtual box in Docker on this computer, and writes the app configuration for
# each way a phone can reach it. Everything keeps running in the background
# until `down`; the data stays in Docker volumes between `down` and `up`.
#
#   sandbox/server.sh up        start (or update) the server and the virtual box
#   sandbox/server.sh status    what runs, where to reach it, health checks
#   sandbox/server.sh accounts  logins stored in the database and their families
#   sandbox/server.sh ssh       how to reach the server through an SSH tunnel
#   sandbox/server.sh logs      follow the Auth, API and box logs
#   sandbox/server.sh down      stop everything, keep the data
#   sandbox/server.sh wipe      stop everything and erase the data
#
# SERVER_HOST=<ip or name> overrides the address written to the Wi-Fi config.
# See sandbox/README.md.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE=(docker compose -f "$ROOT/sandbox/compose.yaml")
DB_CONTAINER=supabase_db_music-box
API_PORT=54321
cd "$ROOT"

say() { printf '\033[1m%s\033[0m\n' "$*"; }
need() { command -v "$1" >/dev/null || { echo "Missing $1 ($2)" >&2; exit 1; }; }

lan_ip() {
  if [[ -n "${SERVER_HOST:-}" ]]; then echo "$SERVER_HOST"; return; fi
  ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}'
}

running() { docker ps --format '{{.Names}}' | grep -qx "$DB_CONTAINER"; }

publishable_key() {
  supabase status -o env 2>/dev/null | sed -n 's/^PUBLISHABLE_KEY="\(.*\)"$/\1/p'
}

psql_db() { docker exec -i "$DB_CONTAINER" psql -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }

write_configs() {
  local key ip
  key="$(publishable_key)"
  ip="$(lan_ip)"
  [[ -n "$key" ]] || { echo "Could not read the publishable key from supabase status" >&2; exit 1; }
  mkdir -p config
  # BOX_SERVER_URL: the address handed to the box during setup. The box is on
  # the Wi-Fi, so it always gets the laptop's LAN address, whatever way the
  # phone itself reaches the server.
  local box_url="http://${ip:-127.0.0.1}:$API_PORT"
  write() {
    printf '{\n  "SUPABASE_URL": "%s",\n  "SUPABASE_PUBLISHABLE_KEY": "%s",\n  "BOX_SERVER_URL": "%s"\n}\n' \
      "$2" "$key" "$box_url" >"config/$1"
  }
  # Phones on the same Wi-Fi as this laptop (the port is exposed on the LAN).
  [[ -n "$ip" ]] && write supabase_lan.json "http://$ip:$API_PORT"
  # SSH tunnel (ssh -L 54321:127.0.0.1:54321 …) or Android over USB (adb reverse).
  write supabase_tunnel.json "http://127.0.0.1:$API_PORT"
  # Android emulator: 10.0.2.2 is the computer running it.
  write supabase_emulator.json "http://10.0.2.2:$API_PORT"
}

health() {
  local url=$1 key
  key="$(publishable_key)"
  if curl -fsS -m 5 -H "apikey: $key" "$url/auth/v1/health" >/dev/null 2>&1; then
    echo "reachable"
  else
    echo "NOT reachable"
  fi
}

cmd_up() {
  need docker "https://docs.docker.com/engine/install/"
  need supabase "https://supabase.com/docs/guides/local-development/cli/getting-started"
  say "Starting Supabase in Docker…"
  if running; then
    echo "Already running."
  else
    supabase start >/dev/null
  fi
  say "Applying new migrations (existing data is kept)…"
  supabase migration up --local
  # The factory box the virtual box pretends to be (idempotent).
  psql_db -q <supabase/seed.sql
  say "Starting the virtual box…"
  "${COMPOSE[@]}" up --build -d --quiet-pull 2>&1 | grep -v -E '^\s*$' | tail -n 3 || true
  write_configs
  cmd_status
}

cmd_status() {
  if ! running; then
    echo "The server is stopped. Start it with: sandbox/server.sh up"
    return 1
  fi
  local ip
  ip="$(lan_ip)"
  say "Containers"
  docker ps --filter name=music-box --format '  {{.Names}}\t{{.Status}}' | sort
  say "Where to reach it"
  printf '  %-34s %s   (%s)\n' "This laptop" "http://127.0.0.1:$API_PORT" "$(health "http://127.0.0.1:$API_PORT")"
  [[ -n "$ip" ]] && printf '  %-34s %s   (%s)\n' "Phones on the same Wi-Fi" "http://$ip:$API_PORT" "$(health "http://$ip:$API_PORT")"
  printf '  %-34s %s\n' "Android emulator" "http://10.0.2.2:$API_PORT"
  printf '  %-34s %s\n' "SSH tunnel / adb reverse" "http://127.0.0.1:$API_PORT  (sandbox/server.sh ssh)"
  printf '  %-34s %s\n' "Studio (database UI)" "http://127.0.0.1:54323"
  printf '  %-34s %s\n' "Virtual box" "http://127.0.0.1:8080"
  say "Run the app against it"
  [[ -n "$ip" ]] && echo "  flutter run --dart-define-from-file=config/supabase_lan.json        # real phone, same Wi-Fi"
  echo "  flutter run --dart-define-from-file=config/supabase_emulator.json   # Android emulator"
  echo "  flutter run --dart-define-from-file=config/supabase_tunnel.json     # SSH tunnel or adb reverse"
  say "Data"
  psql_db -At -c "select '  ' || (select count(*) from public.accounts) || ' accounts · ' ||
                         (select count(*) from public.families) || ' families · ' ||
                         (select count(*) from public.devices) || ' boxes · ' ||
                         (select count(*) from public.messages) || ' messages'"
}

cmd_accounts() {
  running || { echo "The server is stopped." >&2; exit 1; }
  # The password column only shows the hash algorithm: Auth stores bcrypt hashes.
  psql_db -c "
    select a.email,
           a.display_name                                  as name,
           left(u.encrypted_password, 4) || '…'            as password_hash,
           coalesce(string_agg(f.name || ' (' || m.role || ')', ', '), '—') as families,
           to_char(a.created_at, 'YYYY-MM-DD HH24:MI')     as created,
           to_char(u.last_sign_in_at, 'YYYY-MM-DD HH24:MI') as last_sign_in
      from public.accounts a
      join auth.users u on u.id = a.user_id
      left join public.members m on m.user_id = a.user_id
      left join public.families f on f.id = m.family_id
     group by a.user_id, a.email, a.display_name, u.encrypted_password, a.created_at, u.last_sign_in_at
     order by a.created_at"
}

cmd_ssh() {
  local user host
  user="$(id -un)"
  host="$(lan_ip)"
  cat <<EOF
Reach the server through SSH instead of exposing it on the network.

1. On this laptop, turn on the SSH server (once):
     sudo systemctl enable --now sshd

2. On the other computer (developer machine, or the one running an emulator):
     ssh -N -L $API_PORT:127.0.0.1:$API_PORT -L 54323:127.0.0.1:54323 $user@${host:-<laptop-ip>}
   Then http://127.0.0.1:$API_PORT on that computer is this server, and
   http://127.0.0.1:54323 is Studio.

3. Build the app there with config/supabase_tunnel.json (copy it over), or on
   an Android phone plugged in by USB to that computer:
     adb reverse tcp:$API_PORT tcp:$API_PORT
     flutter run --dart-define-from-file=config/supabase_tunnel.json

   From outside this network, forward port 22 on the router (or use a VPN such
   as Tailscale) and replace ${host:-<laptop-ip>} with the public address.
EOF
}

cmd_logs() {
  docker logs -f --since 5m supabase_auth_music-box 2>&1 | sed 's/^/[auth] /' &
  docker logs -f --since 5m supabase_kong_music-box 2>&1 | sed 's/^/[api]  /' &
  "${COMPOSE[@]}" logs -f --since 5m box 2>&1 | sed 's/^/[box]  /' &
  trap 'kill $(jobs -p) 2>/dev/null' EXIT INT TERM
  wait
}

cmd_down() {
  say "Stopping the virtual box and Supabase (data is kept)…"
  "${COMPOSE[@]}" down
  supabase stop
}

cmd_wipe() {
  read -r -p "Erase every account, family, message and file on this server? [y/N] " ok
  [[ "$ok" == [yY] ]] || exit 1
  "${COMPOSE[@]}" down -v
  supabase stop --no-backup
  rm -f config/supabase_lan.json config/supabase_tunnel.json config/supabase_emulator.json
}

case "${1:-status}" in
  up) cmd_up ;;
  status) cmd_status ;;
  accounts) cmd_accounts ;;
  ssh) cmd_ssh ;;
  logs) cmd_logs ;;
  down) cmd_down ;;
  wipe) cmd_wipe ;;
  *) sed -n '2,20p' "$0"; exit 1 ;;
esac
