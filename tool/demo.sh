#!/usr/bin/env bash
# Public demo of the app in the browser, with a QR code to open it.
#
#   tool/demo.sh                    phones on this laptop's Wi-Fi
#   TUNNEL=1 tool/demo.sh           any phone, through a temporary public
#                                   https link (needs cloudflared)
#   DEMO_URL=https://… tool/demo.sh QR code for an address you set up yourself
#                                   (your own tunnel, port forward, domain…)
#
# `make demo` passes the VS Code forwarded address of port 8091 as DEMO_URL
# (see the Makefile); `make demo LAN=1` uses the Wi-Fi address instead.
#
# Two demos, neither of which talks to the server or the box: visitors only
# download static files from tool/demo_server.py, which serves the folder
# read-only, and everything runs in their own browser.
#
#   screens (default)  the clickable design screens (demo/design.html) in a
#                      phone shell with smooth transitions: demo/, built by
#                      demo/build.py into build/demo
#   APP=flutter        the real Flutter app built for the web with sample data
#                      and fake Bluetooth, NFC and microphone
#                      (--dart-define=DEMO=true) into build/web_demo
#
# Env: DEMO_PORT (8091), APP=flutter, REBUILD=1 to force a Flutter build.

set -euo pipefail
cd "$(dirname "$0")/.."

PORT="${DEMO_PORT:-8091}"
QR_PNG=build/demo_qr.png
QR_SVG=build/demo_qr.svg

# ------------------------------------------------------------------ build --
if [[ "${APP:-screens}" == flutter ]]; then
  OUT=build/web_demo
  stamp="$OUT/main.dart.js"
  if [[ "${REBUILD:-}" == 1 || ! -f "$stamp" ]] \
     || [[ -n "$(find lib web assets pubspec.yaml pubspec.lock -newer "$stamp" -print -quit)" ]]; then
    echo "Building the Flutter web demo…"
    flutter build web --release --dart-define=DEMO=true -o "$OUT" --no-wasm-dry-run >/dev/null
  fi
else
  OUT=build/demo
  python3 demo/build.py demo/design.html "$OUT" >/dev/null
fi

# ------------------------------------------------------------------ serve --
if ss -ltn "sport = :$PORT" | grep -q LISTEN; then
  echo "Port $PORT is already in use. Stop what uses it or pick another: DEMO_PORT=8092 make demo" >&2
  exit 1
fi

pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; }
trap cleanup EXIT INT TERM

python3 tool/demo_server.py "$OUT" "$PORT" &
pids+=($!)
for _ in {1..20}; do curl -fsS -m 1 -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.25; done
curl -fsS -m 1 -o /dev/null "http://127.0.0.1:$PORT/" || { echo "The demo server did not start." >&2; exit 1; }

# -------------------------------------------------------------------- url --
if [[ -n "${DEMO_URL:-}" ]]; then
  url="$DEMO_URL"
elif [[ "${TUNNEL:-}" == 1 ]]; then
  if ! command -v cloudflared >/dev/null; then
    echo "TUNNEL=1 needs cloudflared (Arch: sudo pacman -S cloudflared). No account is needed." >&2
    exit 1
  fi
  log=$(mktemp)
  cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:$PORT" >"$log" 2>&1 &
  pids+=($!)
  url=
  for _ in {1..60}; do
    url=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$log" | head -n 1 || true)
    [[ -n "$url" ]] && break
    sleep 0.5
  done
  [[ -n "$url" ]] || { echo "cloudflared gave no address:" >&2; tail -n 20 "$log" >&2; exit 1; }
else
  ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") print $(i + 1)}')
  [[ -n "$ip" ]] || { echo "No network address: connect to Wi-Fi first." >&2; exit 1; }
  url="http://$ip:$PORT"
fi

# --------------------------------------------------------------------- qr --
qrencode -l M -m 2 -s 12 -o "$QR_PNG" "$url"
qrencode -l M -m 2 -t SVG -o "$QR_SVG" "$url"
# The screens demo shows it beside the phone on a laptop screen or projector.
[[ "$OUT" == build/demo ]] && cp "$QR_SVG" "$OUT/qr.svg"

echo
qrencode -l M -m 2 -t ansiutf8 "$url"
echo
echo "Music Box demo   $url"
echo "QR code          $QR_PNG (print: $QR_SVG)"
if [[ -z "${DEMO_URL:-}" && "${TUNNEL:-}" != 1 ]]; then
  echo "Reachable from   phones on the same Wi-Fi as this laptop."
  echo "                 For any phone (mobile data, other networks): TUNNEL=1 make demo"
fi
echo "Visitors get sample data in their own browser; nothing reaches the server or the box."
echo "Ctrl+C to stop."
echo
wait "${pids[0]}"
