#!/bin/bash
# gw-setup-mullvad.sh - Phase 2 Mullvad stage: wg0 + kill switch. Run as root on gw. Safe to rerun.
#   Inputs (uploaded by 50-gw-mullvad.ps1 into /home/ops/agentlab-in, a 0700 dir):
#     mullvad.conf                 - the WireGuard config (NEVER printed or logged by this script)
#     gw-nftables.conf.template    - ruleset with @ENDPOINT@ / @WGPORT@ placeholders
#   Takes full effect after a reboot (the 50-gw-mullvad.ps1 caller reboots gw).
set -euo pipefail
IN=/home/ops/agentlab-in
WG=/etc/wireguard/wg0.conf
umask 077

# 1. Install the config: root-owned, 0600. A fresh upload replaces the installed copy; the upload is then shredded.
install -d -m 700 -o root -g root /etc/wireguard
if [ -f "$IN/mullvad.conf" ]; then
  install -m 600 -o root -g root "$IN/mullvad.conf" "$WG"
  shred -u "$IN/mullvad.conf"
  echo "installed $WG (0600 root)"
fi
[ -s "$WG" ] || { echo "ERROR: $WG missing; upload mullvad.conf first"; exit 1; }

# 2. Edit in place without printing: drop DNS and hook lines (nftables owns the kill switch),
#    and strip IPv6 entries from Address/AllowedIPs (IPv6 is disabled on gw; wg-quick would fail on them).
sed -i -E 's/\r$//' "$WG"   # Windows downloads may have CRLF line endings
sed -i -E '/^[[:space:]]*(DNS|PostUp|PreDown|PostDown|PreUp)[[:space:]]*=/Id' "$WG"
awk -F'=' 'BEGIN{OFS="="}
  /^[[:space:]]*(Address|AllowedIPs)[[:space:]]*=/ {
    key=$1; val=substr($0, index($0,"=")+1); n=split(val, parts, ","); out=""
    for (i=1;i<=n;i++){ p=parts[i]; gsub(/^[[:space:]]+|[[:space:]]+$/,"",p); if (p !~ /:/) out = out (out==""?"":", ") p }
    print key "= " out; next }
  { print }' "$WG" > "$WG.tmp" && mv "$WG.tmp" "$WG" && chmod 600 "$WG"
grep -qiE '^[[:space:]]*Address[[:space:]]*=[[:space:]]*[0-9]' "$WG"       || { echo "ERROR: no IPv4 Address left in $WG"; exit 1; }
grep -qiE '^[[:space:]]*AllowedIPs[[:space:]]*=.*0\.0\.0\.0/0' "$WG"      || { echo "ERROR: AllowedIPs lacks 0.0.0.0/0"; exit 1; }
grep -qiE '^[[:space:]]*(DNS|PostUp|PreDown|PostDown|PreUp)[[:space:]]*=' "$WG" && { echo "ERROR: hook/DNS line still present"; exit 1; }

# 3. Endpoint must be a literal IPv4:port (the kill switch names it, and there is no DNS before the tunnel).
EP=$(grep -iE '^[[:space:]]*Endpoint[[:space:]]*=' "$WG" | head -1 | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]+$//')
EP_IP=${EP%:*}; EP_PORT=${EP##*:}
[[ $EP_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { echo "ERROR: Endpoint is not an IPv4 address (hostname or IPv6?)"; exit 1; }
[[ $EP_PORT =~ ^[0-9]{1,5}$ ]] || { echo "ERROR: Endpoint port not numeric"; exit 1; }
echo "endpoint: IPv4 address, UDP port $EP_PORT"   # the IP goes only into nftables.conf

# 4. Kill-switch ruleset from the template = the latch's "mullvad" mode; syntax-check before installing.
install -d -m 755 -o root -g root /etc/agentlab
sed -e "s/@ENDPOINT@/$EP_IP/" -e "s/@WGPORT@/$EP_PORT/" "$IN/gw-nftables.conf.template" > /etc/agentlab/nftables-mullvad.conf.new
nft -c -f /etc/agentlab/nftables-mullvad.conf.new
install -m 644 -o root -g root /etc/agentlab/nftables-mullvad.conf.new /etc/agentlab/nftables-mullvad.conf
rm -f /etc/agentlab/nftables-mullvad.conf.new
echo "/etc/agentlab/nftables-mullvad.conf installed (nft -c OK)"

# 5. Engage the latch (mullvad mode): kill switch loaded first, then resolver 10.64.0.1, forwarding, wg0 up.
#    Switch back any time with agentlab-netmode direct (host: Set-AgentNet.ps1 -Mode direct).
[ -x /usr/local/sbin/agentlab-netmode ] || { echo "ERROR: agentlab-netmode not installed (run Set-AgentNet.ps1 first)"; exit 1; }
/usr/local/sbin/agentlab-netmode mullvad
echo "gw-setup-mullvad: OK."
