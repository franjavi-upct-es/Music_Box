#!/usr/bin/env bash
# Builds the iPhone app on Linux (no Xcode) with the values in a config file
# (default config/supabase_live.json) and installs it on the iPhone connected
# by USB. Extra KEY=VALUE arguments become dart-defines too.
#
#   tool/install_ios.sh            # build + install
#   tool/install_ios.sh --no-install
#   CONFIG=config/supabase_lan.json tool/install_ios.sh BOX_SIM_URL=http://10.0.0.5:8080
#
# `make run PHONE=iphone` (Makefile) picks the config and defines for you.
#
# Needs omarchy-apple-dev with flutter/setup.sh run once per Flutter version
# (OMARCHY_APPLE_DEV, default ~/omarchy-apple-dev). Close the app on the phone
# first: the install waits while the old copy is running.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
build=${OMARCHY_APPLE_DEV:-$HOME/omarchy-apple-dev}/flutter/build.sh
config=${CONFIG:-$root/config/supabase_live.json}
install=--install
if [ "${1:-}" = --no-install ]; then install=; shift; fi
[ -f "$config" ] || { echo "Missing $config (sandbox/server.sh up writes the local ones)" >&2; exit 1; }

# The Linux builder resolves its engine files relative to the Flutter SDK.
# A mise shim resolves to mise itself, so pass through the actual executable.
if [ -z "${FLUTTER:-}" ] && command -v flutter >/dev/null && command -v mise >/dev/null; then
  if [ "$(readlink -f "$(command -v flutter)")" = "$(readlink -f "$(command -v mise)")" ]; then
    export FLUTTER
    FLUTTER=$(mise which flutter)
  fi
fi

# Every non-empty value in the JSON becomes a KEY=VALUE dart-define.
mapfile -t defines < <(python3 -c '
import json, sys
for k, v in json.load(open(sys.argv[1])).items():
    if v: print(f"{k}={v}")
' "$config")
defines+=("$@")

if [ -n "$install" ]; then
  # xtool's automatic signing does not provision the NFC Tag Reading entitlement.
  defines+=(IOS_NFC_TAG_READING=false)
  printf '%s\n' 'This xtool install uses standard signing. In-app NFC scanning requires an NFC Tag Reading profile.' >&2
fi

exec "$build" $install "$root" "${defines[@]}"
