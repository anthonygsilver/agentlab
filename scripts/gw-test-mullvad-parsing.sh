#!/bin/bash
# gw-test-mullvad-parsing.sh - dry test of gw-setup-mullvad.sh's edits using a FAKE config. Installs nothing.
# Usage (on host): scp gw-nftables.conf.template gw:/tmp/ ; ssh gw bash -s < gw-test-mullvad-parsing.sh
set -euo pipefail
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/wg0.conf" <<'EOF'
[Interface]
# Device: Fake Test
PrivateKey = AAAAfakefakefakefakefakefakefakefakefakefake=
Address = 10.65.1.2/32,fc00:bbbb:bbbb:bb01::2:102/128
DNS = 10.64.0.1
PostUp = iptables -I OUTPUT ! -o %i -j REJECT
PreDown = iptables -D OUTPUT ! -o %i -j REJECT

[Peer]
PublicKey = BBBBfakefakefakefakefakefakefakefakefakefake=
AllowedIPs = 0.0.0.0/0,::/0
Endpoint = 203.0.113.7:51820
EOF
WG=$T/wg0.conf
sed -i -E '/^[[:space:]]*(DNS|PostUp|PreDown|PostDown|PreUp)[[:space:]]*=/Id' "$WG"
awk -F'=' 'BEGIN{OFS="="}
  /^[[:space:]]*(Address|AllowedIPs)[[:space:]]*=/ {
    key=$1; val=substr($0, index($0,"=")+1); n=split(val, parts, ","); out=""
    for (i=1;i<=n;i++){ p=parts[i]; gsub(/^[[:space:]]+|[[:space:]]+$/,"",p); if (p !~ /:/) out = out (out==""?"":", ") p }
    print key "= " out; next }
  { print }' "$WG" > "$WG.tmp" && mv "$WG.tmp" "$WG"
echo "--- edited FAKE config (no real secrets):"; cat "$WG"
EP=$(grep -iE '^[[:space:]]*Endpoint[[:space:]]*=' "$WG" | head -1 | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]+$//')
EP_IP=${EP%:*}; EP_PORT=${EP##*:}
echo "--- parsed endpoint: ip=$EP_IP port=$EP_PORT"
sed -e "s/@ENDPOINT@/$EP_IP/" -e "s/@WGPORT@/$EP_PORT/" /tmp/gw-nftables.conf.template > "$T/nft.conf"
sudo -n /usr/sbin/nft -c -f "$T/nft.conf" && echo "--- nft -c: OK"
grep -n 'ENDPOINT\|WGPORT\|dport 22' "$T/nft.conf"
