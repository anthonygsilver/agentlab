#!/bin/bash
# gw-acceptance.sh - gw acceptance checks for the current latch mode, run as ops on gw:
#   ssh gw bash -s -- <home-router-ip> < gw-acceptance.sh
# Prints PASS/FAIL per check; exit code = number of failures. Never prints wg0.conf.
ROUTER=${1:-}
fail=0
check() { if [ "$2" = 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; fail=$((fail+1)); fi; }
MODE=$(cat /etc/agentlab/netmode 2>/dev/null || echo none)
echo "latch mode: $MODE"
[ "$MODE" = direct ] || [ "$MODE" = mullvad ]; check "latch is set (direct or mullvad)" $?

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sudo -n /usr/sbin/nft list table inet gw > "$T/live" 2>/dev/null
j=$(curl -s -m 15 https://am.i.mullvad.net/json)

if [ "$MODE" = mullvad ]; then
  # wg show: recent handshake (< 180 s)
  hs=$(sudo -n wg show wg0 latest-handshakes 2>/dev/null | awk '{print $2}' | head -1)
  now=$(date +%s); age=$(( ${hs:-0} > 0 ? now - hs : 999999 ))
  [ "${hs:-0}" -gt 0 ] && [ "$age" -lt 180 ]; check "wg0 handshake ${age}s ago" $?
  echo "$j" | grep -q '"mullvad_exit_ip": *true'; check "am.i.mullvad.net: mullvad_exit_ip true" $?
  echo "      $(echo "$j" | grep -oE '"(mullvad_exit_ip_hostname|city|country)": *"[^"]*"' | tr '\n' ' ')"
  for r in 'oifname "wg0" masquerade' 'oifname "lan0" ip daddr 10.66.0.10 tcp dport 22 accept'; do
    grep -qF "$r" "$T/live"; check "live ruleset has: $r" $?
  done
  grep -qE 'oifname "lan0" oifname "wan0".*accept' "$T/live"; [ $? != 0 ]; check "no lan0 -> wan0 accept (kill switch)" $?
  [ "$(grep -v '^#' /etc/resolv.conf | grep nameserver)" = "nameserver 10.64.0.1" ]; check "resolv.conf = 10.64.0.1 only" $?
elif [ "$MODE" = direct ]; then
  echo "$j" | grep -q '"mullvad_exit_ip": *false'; check "gw has direct internet (not a Mullvad exit)" $?
  for r in 'oifname "wan0" masquerade' 'dnat ip to 9.9.9.9'; do
    grep -qF "$r" "$T/live"; check "live ruleset has: $r" $?
  done
  n=$(grep -cE 'ip daddr @blocked4 counter packets [0-9]+ bytes [0-9]+ drop' "$T/live")
  [ "$n" = 2 ]; check "private/local ranges dropped out wan0 for agent and gw ($n rules)" $?
  ip link show wg0 >/dev/null 2>&1; [ $? != 0 ]; check "wg0 is down" $?
  [ "$(grep -v '^#' /etc/resolv.conf | grep nameserver)" = "nameserver 9.9.9.9" ]; check "resolv.conf = 9.9.9.9 only" $?
fi

# Both modes
sudo -n /usr/sbin/nft -c -f /etc/nftables.conf >/dev/null 2>&1; check "/etc/nftables.conf passes nft -c" $?
for r in 'dnat ip to 10.77.0.1:8080' 'ct status dnat accept'; do
  grep -qF "$r" "$T/live"; check "live ruleset has: $r" $?
done
c=$(grep -c 'policy drop' "$T/live"); [ "$c" = 3 ]; check "input/forward/output all policy drop ($c)" $?
systemctl is-enabled --quiet nftables.service; check "nftables.service enabled (latch survives reboot)" $?
if [ "$MODE" = mullvad ]; then systemctl is-enabled --quiet wg-quick@wg0.service; check "wg-quick@wg0 enabled" $?
else systemctl is-enabled --quiet wg-quick@wg0.service; [ $? != 0 ]; check "wg-quick@wg0 not enabled" $?; fi

# sshd only on 10.77.0.2
l=$(sudo -n ss -Htlnp | grep sshd | awk '{print $4}' | sort -u | tr '\n' ' ')
[ "$l" = "10.77.0.2:22 " ]; check "sshd listens only on 10.77.0.2:22 ($l)" $?

# IPv6 + forwarding
[ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6)" = 1 ]; check "IPv6 disabled" $?
[ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ]; check "ip_forward = 1" $?

# VirtualBox NAT's host (10.0.2.2) and DNS proxy (10.0.2.3), and the home LAN, unreachable from gw.
curl -s -m 3 -o /dev/null http://10.0.2.2/; rc=$?
[ "$rc" -ne 0 ]; check "curl http://10.0.2.2/ fails (curl rc=$rc)" $?
dig +time=2 +tries=1 @10.0.2.3 example.com >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ]; check "dig @10.0.2.3 example.com fails (dig rc=$rc)" $?
if [ -z "$ROUTER" ]; then echo "WARN  no router IP given; skipped (pass it as the first argument)"
else ping -c 1 -W 2 "$ROUTER" >/dev/null 2>&1; [ $? != 0 ]; check "home router $ROUTER unreachable from gw" $?; fi
echo "failures: $fail"; exit $fail
