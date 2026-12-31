#!/bin/bash
# gw-status.sh - read-only status of gw. Run as ops:  ssh gw bash -s < gw-status.sh
echo "== hostname: $(hostname)"
echo "== links";  ip -br link
echo "== addrs";  ip -br addr
echo "== routes"; ip route
echo "== sysctl: disable_ipv6(all)=$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6) ip_forward=$(cat /proc/sys/net/ipv4/ip_forward)"
echo "== IPv6 addresses: $( [ -e /proc/net/if_inet6 ] && wc -l < /proc/net/if_inet6 || echo 0)"
echo "== listening sockets (tcp+udp)"; sudo -n ss -tulnp | sed 1d
echo "== failed units"; systemctl --failed --no-legend || true
echo "== services: networkd=$(systemctl is-active systemd-networkd) nftables=$(systemctl is-enabled nftables 2>/dev/null) wg0=$(systemctl is-active wg-quick@wg0 2>/dev/null)"
echo "== nft tables"; sudo -n nft list tables
if ip link show wg0 >/dev/null 2>&1; then echo "== wg"; sudo -n wg show wg0 | grep -E 'handshake|transfer' ; fi
