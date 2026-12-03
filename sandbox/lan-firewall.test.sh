#!/bin/sh
# Checks sandbox/lan-firewall.sh in a throwaway container with its own network
# stack (the host firewall is never touched, no sudo needed):
#
#   docker run --rm --cap-add NET_ADMIN --cap-add SYS_ADMIN \
#     --sysctl net.ipv4.ip_forward=1 -v "$PWD/sandbox:/w:ro" \
#     alpine:3 sh /w/lan-firewall.test.sh
#
# The container plays the laptop: "wlan0" leads to another computer on the
# Wi-Fi (netns lan), "br-test" to the containers (netns svc), with the same
# DNAT + DOCKER-USER layout Docker creates for published ports.
set -eu
apk add -q --no-progress bash iptables ip6tables iproute2 socat netcat-openbsd >/dev/null

ip netns add lan
ip netns add svc
ip link add wlan0 type veth peer name eth0 netns lan
ip link add br-test type veth peer name eth0 netns svc
ip addr add 10.9.0.1/24 dev wlan0 && ip link set wlan0 up
ip addr add 172.30.0.1/24 dev br-test && ip link set br-test up
for ns in lan svc; do ip -n $ns link set lo up; ip -n $ns link set eth0 up; done
ip -n lan addr add 10.9.0.2/24 dev eth0 && ip -n lan route add default via 10.9.0.1
ip -n svc addr add 172.30.0.2/24 dev eth0 && ip -n svc route add default via 172.30.0.1

# Like Docker: DOCKER-USER first in FORWARD, DNAT from published to container port.
iptables -N DOCKER-USER && iptables -A DOCKER-USER -j RETURN
iptables -I FORWARD -j DOCKER-USER
for map in 54321:8000 54322:5432 54323:3000 54327:4000 8080:8080 9999:9999; do
  iptables -t nat -A PREROUTING -p tcp --dport "${map%%:*}" -j DNAT --to-destination "172.30.0.2:${map##*:}"
  ip netns exec svc socat "TCP-LISTEN:${map##*:},fork,reuseaddr" SYSTEM:'echo ok' &
done
# A port served by the host itself (the docker-proxy path, as for IPv6).
socat TCP-LISTEN:54325,fork,reuseaddr SYSTEM:'echo ok' &
sleep 1

failures=0
expect() { # expect <open|closed> <port> <from: lan|self>
  if [ "$3" = lan ]; then ip netns exec lan nc -z -w 2 10.9.0.1 "$2" 2>/dev/null && got=open || got=closed
  else nc -z -w 2 127.0.0.1 "$2" 2>/dev/null && got=open || got=closed; fi
  if [ "$got" = "$1" ]; then echo "  ok   $2 from $3: $got"
  else echo "  FAIL $2 from $3: $got, expected $1"; failures=$((failures + 1)); fi
}

echo "Before: every published port answers the other computer"
for p in 54321 54322 54323 8080 54325; do expect open $p lan; done

echo "After apply (twice, to check it is idempotent)"
bash /w/lan-firewall.sh apply >/dev/null
bash /w/lan-firewall.sh apply >/dev/null
expect open 54321 lan     # the API gateway, for phones
expect closed 54322 lan   # Postgres
expect closed 54323 lan   # Studio
expect closed 54327 lan   # analytics
expect closed 8080 lan    # virtual box page
expect closed 54325 lan   # host-served port (INPUT path)
expect open 9999 lan      # ports outside the list are left alone
expect open 54325 self    # the laptop itself still reaches everything
hooks=$(iptables -S DOCKER-USER | grep -c MUSICBOX-LAN || true)
[ "$hooks" = 1 ] && echo "  ok   one hook in DOCKER-USER" || { echo "  FAIL $hooks hooks in DOCKER-USER"; failures=$((failures + 1)); }

echo "After remove: back to how it was"
bash /w/lan-firewall.sh remove >/dev/null
for p in 54322 54323 8080 54325; do expect open $p lan; done
if iptables -S | grep -q MUSICBOX; then echo "  FAIL rules left behind"; failures=$((failures + 1)); else echo "  ok   no rules left"; fi

[ "$failures" = 0 ] && echo "All checks passed." || { echo "$failures check(s) failed."; exit 1; }
