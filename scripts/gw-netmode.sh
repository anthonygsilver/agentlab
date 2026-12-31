#!/bin/bash
# agentlab-netmode - the Mullvad latch on gw. Installed as /usr/local/sbin/agentlab-netmode (root).
#   agentlab-netmode status    show the latch, the loaded ruleset, wg0, forwarding, DNS
#   agentlab-netmode direct    latch OFF: agent internet via wan0 (home IP), private ranges blocked, DNS -> Quad9
#   agentlab-netmode mullvad   latch ON: agent internet only via wg0. FAIL-CLOSED: if the tunnel is down, the agent
#                              has no internet (never falls back to direct). Needs a Mullvad config installed.
# The latch persists across reboots: the active ruleset is /etc/nftables.conf (loaded by nftables.service at boot),
# wg-quick@wg0 is enabled only in mullvad mode, and the mode is recorded in /etc/agentlab/netmode.
# Never prints the WireGuard config.
set -euo pipefail
D=/etc/agentlab
DIRECT=$D/nftables-direct.conf
MULLVAD=$D/nftables-mullvad.conf
WG=/etc/wireguard/wg0.conf
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }

set_resolver() { printf 'nameserver %s\n' "$1" > /etc/resolv.conf.new; chmod 644 /etc/resolv.conf.new; mv /etc/resolv.conf.new /etc/resolv.conf; }
forwarding_on() {
  printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/91-agentlab-forward.conf   # sorts after 90-agentlab.conf (=0)
  sysctl -q -w net.ipv4.ip_forward=1
}
loaded_mode() {
  local r; r=$(nft list table inet gw 2>/dev/null) || { echo none; return; }
  if   grep -qF 'oifname "wg0" masquerade' <<<"$r"; then echo mullvad
  elif grep -qF 'oifname "wan0" masquerade' <<<"$r"; then echo direct
  else echo unknown; fi
}

case "${1:-status}" in
  direct)
    [ -s "$DIRECT" ] || { echo "ERROR: $DIRECT missing"; exit 1; }
    nft -c -f "$DIRECT"
    if systemctl list-unit-files wg-quick@.service >/dev/null 2>&1; then
      systemctl disable --now wg-quick@wg0.service >/dev/null 2>&1 || true
    fi
    nft -f "$DIRECT"                                   # atomic: flush + load in one transaction
    install -m 644 "$DIRECT" /etc/nftables.conf
    set_resolver 9.9.9.9
    forwarding_on
    systemctl enable nftables.service >/dev/null 2>&1
    echo direct > "$D/netmode"
    echo "latch OFF: direct mode (agent egress = home IP via wan0; private ranges blocked; DNS -> Quad9)"
    ;;
  mullvad)
    [ -s "$MULLVAD" ] || { echo "ERROR: $MULLVAD missing - run 50-gw-mullvad.ps1 (needs a Mullvad config)"; exit 1; }
    [ -s "$WG" ] || { echo "ERROR: $WG missing - run 50-gw-mullvad.ps1"; exit 1; }
    nft -c -f "$MULLVAD"
    nft -f "$MULLVAD"                                  # kill switch first: from here lan0 -> wan0 is dropped
    install -m 644 "$MULLVAD" /etc/nftables.conf
    set_resolver 10.64.0.1
    forwarding_on
    systemctl enable nftables.service >/dev/null 2>&1
    echo mullvad > "$D/netmode"
    systemctl enable wg-quick@wg0.service >/dev/null 2>&1
    systemctl restart wg-quick@wg0.service
    echo "latch ON: mullvad mode (agent egress only via wg0; fail-closed if the tunnel drops)"
    ;;
  status) ;;
  *) echo "usage: agentlab-netmode status|direct|mullvad"; exit 2 ;;
esac

echo "latch file:     $(cat "$D/netmode" 2>/dev/null || echo unset)"
echo "loaded ruleset: $(loaded_mode)"
echo "ip_forward:     $(cat /proc/sys/net/ipv4/ip_forward)"
echo "gw resolver:    $(grep -m1 '^nameserver' /etc/resolv.conf | awk '{print $2}')"
if ip link show wg0 >/dev/null 2>&1; then
  hs=$(wg show wg0 latest-handshakes 2>/dev/null | awk '{print $2}' | head -1)
  if [ "${hs:-0}" -gt 0 ]; then echo "wg0:            up, last handshake $(( $(date +%s) - hs ))s ago"; else echo "wg0:            up, NO handshake yet"; fi
else
  echo "wg0:            down"
fi
f=$(cat "$D/netmode" 2>/dev/null || echo none); l=$(loaded_mode)
[ "$f" = "$l" ] || { echo "WARNING: latch file ($f) and loaded ruleset ($l) disagree"; exit 3; }
