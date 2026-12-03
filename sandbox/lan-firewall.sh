#!/usr/bin/env bash
# Music Box · only the API gateway (port 54321) reachable from the network.
#
# The Supabase CLI publishes every port on all interfaces, and Docker's
# published ports skip ufw (Docker routes them through FORWARD → DOCKER-USER).
# This keeps 54321 open for phones and drops connections from other computers
# to the rest: Postgres 54322, Studio 54323, Mailpit 54324, analytics 54327,
# anything else in 54320-54329, and the virtual box page 8080. This laptop
# itself (and containers) still reach everything, e.g. Studio on 127.0.0.1.
#
#   sudo sandbox/lan-firewall.sh apply      add the rules now (until reboot)
#   sudo sandbox/lan-firewall.sh install    apply at every boot and Docker restart
#   sudo sandbox/lan-firewall.sh status     show the rules and what they dropped
#   sudo sandbox/lan-firewall.sh remove     take the rules away
#   sudo sandbox/lan-firewall.sh uninstall  remove the rules and the boot service
#        sandbox/lan-firewall.sh ports      (no sudo) published ports: open or blocked
#
# Ports can be changed with ALLOW_PORT and BLOCK_PORTS (space-separated ports
# or first:last ranges), e.g. BLOCK_PORTS="54320:54329" to leave 8080 alone.
# Note: blocking 8080 applies to anything on this laptop published on 8080.

set -euo pipefail

ALLOW_PORT="${ALLOW_PORT:-54321}"
BLOCK_PORTS="${BLOCK_PORTS:-54320:54329 8080}"

FWD_CHAIN=MUSICBOX-LAN     # hooked from DOCKER-USER (published container ports)
IN_CHAIN=MUSICBOX-LAN-IN   # hooked from INPUT (docker-proxy, e.g. IPv6)
UNIT=music-box-lan-firewall.service
INSTALLED=/usr/local/sbin/music-box-lan-firewall

need_root() {
  [[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0 ${1:-}" >&2; exit 1; }
}

# Both address families; skips one whose tool is missing.
families() {
  local t
  for t in iptables ip6tables; do command -v "$t" >/dev/null && echo "$t"; done
}

has_chain() { "$1" -n -L "$2" >/dev/null 2>&1; }

# Creates (or empties) a chain and fills it with the rules for one hook.
fill_chain() {
  local ipt=$1 chain=$2 match=$3 p
  if has_chain "$ipt" "$chain"; then "$ipt" -F "$chain"; else "$ipt" -N "$chain"; fi
  # Replies to connections that are already allowed, and the laptop itself.
  "$ipt" -A "$chain" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  "$ipt" -A "$chain" -i lo -j RETURN
  # Containers talking to each other or out to the internet.
  "$ipt" -A "$chain" -i docker0 -j RETURN
  "$ipt" -A "$chain" -i br-+ -j RETURN
  if [[ $match == conntrack ]]; then
    # After Docker's DNAT the packet carries the container port (5432…);
    # conntrack still knows the port the other computer asked for (54322…).
    "$ipt" -A "$chain" -p tcp -m conntrack --ctdir ORIGINAL --ctorigdstport "$ALLOW_PORT" -j RETURN
    for p in $BLOCK_PORTS; do
      "$ipt" -A "$chain" -p tcp -m conntrack --ctdir ORIGINAL --ctorigdstport "$p" -j DROP
    done
  else
    "$ipt" -A "$chain" -p tcp --dport "$ALLOW_PORT" -j RETURN
    for p in $BLOCK_PORTS; do
      "$ipt" -A "$chain" -p tcp --dport "$p" -j DROP
    done
  fi
}

hook() {
  local ipt=$1 parent=$2 chain=$3
  "$ipt" -C "$parent" -j "$chain" 2>/dev/null || "$ipt" -I "$parent" 1 -j "$chain"
}

unhook() {
  local ipt=$1 parent=$2 chain=$3
  while "$ipt" -D "$parent" -j "$chain" 2>/dev/null; do :; done
  if has_chain "$ipt" "$chain"; then "$ipt" -F "$chain"; "$ipt" -X "$chain"; fi
}

cmd_apply() {
  need_root apply
  local ipt hooked=0
  for ipt in $(families); do
    if has_chain "$ipt" DOCKER-USER; then
      fill_chain "$ipt" "$FWD_CHAIN" conntrack
      hook "$ipt" DOCKER-USER "$FWD_CHAIN"
      hooked=1
    fi
    fill_chain "$ipt" "$IN_CHAIN" dport
    hook "$ipt" INPUT "$IN_CHAIN"
  done
  if [[ $hooked == 0 ]]; then
    echo "Docker's DOCKER-USER chain is missing: start Docker, then run this again." >&2
    exit 1
  fi
  echo "From the network: port $ALLOW_PORT open; blocked: $BLOCK_PORTS."
  cmd_ports || true
}

cmd_remove() {
  need_root remove
  local ipt
  for ipt in $(families); do
    unhook "$ipt" DOCKER-USER "$FWD_CHAIN"
    unhook "$ipt" INPUT "$IN_CHAIN"
  done
  echo "Rules removed: every published port is reachable from the network again."
}

cmd_status() {
  need_root status
  local ipt chain
  for ipt in $(families); do
    for chain in "$FWD_CHAIN" "$IN_CHAIN"; do
      if has_chain "$ipt" "$chain"; then
        echo "== $ipt $chain (packets/bytes dropped or let through)"
        "$ipt" -L "$chain" -v -n --line-numbers | tail -n +2
      else
        echo "== $ipt $chain: not active"
      fi
    done
  done
  systemctl is-enabled "$UNIT" >/dev/null 2>&1 && echo "Boot service: $UNIT enabled" || echo "Boot service: not installed"
}

# Without root: compares what Docker publishes with the block list.
in_block_list() {
  local port=$1 p
  [[ $port == "$ALLOW_PORT" ]] && return 1
  for p in $BLOCK_PORTS; do
    if [[ $p == *:* ]]; then
      (( port >= ${p%%:*} && port <= ${p##*:} )) && return 0
    elif [[ $port == "$p" ]]; then
      return 0
    fi
  done
  return 1
}

cmd_ports() {
  command -v docker >/dev/null || return 0
  local port open=() blocked=() exposed=()
  while read -r port; do
    if [[ $port == "$ALLOW_PORT" ]]; then open+=("$port")
    elif in_block_list "$port"; then blocked+=("$port")
    else exposed+=("$port")
    fi
  done < <(docker ps --filter name=music-box --format '{{.Ports}}' |
    tr ',' '\n' | sed -n 's/^ *0\.0\.0\.0:\([0-9]*\)->.*/\1/p' | sort -un)
  echo "Music Box ports published by Docker:"
  echo "  open to the network : ${open[*]:-none}"
  echo "  blocked (if applied): ${blocked[*]:-none}"
  if ((${#exposed[@]})); then
    echo "  NOT covered         : ${exposed[*]}  (add them to BLOCK_PORTS)"
    return 1
  fi
}

cmd_install() {
  need_root install
  install -m 0755 "$(readlink -f "$0")" "$INSTALLED"
  cat >"/etc/systemd/system/$UNIT" <<EOF
[Unit]
Description=Music Box: only port $ALLOW_PORT of the local Supabase reachable from the network
After=docker.service
PartOf=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
Environment="ALLOW_PORT=$ALLOW_PORT" "BLOCK_PORTS=$BLOCK_PORTS"
ExecStart=$INSTALLED apply
ExecStop=$INSTALLED remove

[Install]
WantedBy=docker.service
EOF
  systemctl daemon-reload
  systemctl enable --now "$UNIT"
  echo "Installed: applied now, at every boot and whenever Docker restarts."
}

cmd_uninstall() {
  need_root uninstall
  systemctl disable --now "$UNIT" 2>/dev/null || true
  rm -f "/etc/systemd/system/$UNIT" "$INSTALLED"
  systemctl daemon-reload
  cmd_remove
}

case "${1:-}" in
  apply) cmd_apply ;;
  remove) cmd_remove ;;
  status) cmd_status ;;
  ports) cmd_ports ;;
  install) cmd_install ;;
  uninstall) cmd_uninstall ;;
  *) sed -n '2,22p' "$0"; exit 1 ;;
esac
