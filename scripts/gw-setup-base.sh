#!/bin/bash
# gw-setup-base.sh - Phase 2 base config for gw (everything that doesn't need Mullvad).
# Run as root on gw. Safe to rerun. Takes effect after a reboot (sshd/network are not restarted live,
# so the current SSH session over the temporary NAT forward survives).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

MAC_WAN=08:00:27:a7:00:01
MAC_LAN=08:00:27:a7:00:02
MAC_HOST=08:00:27:a7:00:03

# 0. Hostname gw (the installer may have left "debian").
if [ "$(hostname)" != gw ]; then
  hostnamectl set-hostname gw
  sed -i -E 's/^(127\.0\.1\.1\s+).*/\1gw/' /etc/hosts
  grep -q '^127\.0\.1\.1' /etc/hosts || echo '127.0.1.1	gw' >> /etc/hosts
  echo "hostname set to gw"
fi

# 1. Packages. curl and dig (bind9-dnsutils) are needed for the acceptance checks.
apt-get update -q
apt-get install -y -q --no-install-recommends wireguard-tools nftables curl bind9-dnsutils

# 2. Interface names by MAC (.link) and addresses (.network) for systemd-networkd.
install -d -m 755 /etc/systemd/network
write() { # write <path> <content> only if changed
  if [ ! -f "$1" ] || [ "$(cat "$1")" != "$2" ]; then printf '%s\n' "$2" > "$1"; echo "wrote $1"; fi
}
for pair in "wan0 $MAC_WAN" "lan0 $MAC_LAN" "host0 $MAC_HOST"; do
  set -- $pair
  write /etc/systemd/network/10-$1.link "[Match]
MACAddress=$2

[Link]
Name=$1"
done
write /etc/systemd/network/20-wan0.network "[Match]
Name=wan0

[Network]
DHCP=ipv4
LinkLocalAddressing=no
IPv6AcceptRA=no

[DHCPv4]
UseDNS=no
UseNTP=no"
write /etc/systemd/network/20-lan0.network "[Match]
Name=lan0

[Network]
Address=10.66.0.1/24
LinkLocalAddressing=no
IPv6AcceptRA=no
ConfigureWithoutCarrier=yes"
write /etc/systemd/network/20-host0.network "[Match]
Name=host0

[Network]
Address=10.77.0.2/24
LinkLocalAddressing=no
IPv6AcceptRA=no
ConfigureWithoutCarrier=yes"

# 3. sysctls. IPv6 off everywhere. ip_forward=0 here; agentlab-netmode turns it on via 91-agentlab-forward.conf
#    (sorts later, so it wins) only together with a drop-policy ruleset (direct or mullvad latch).
#    ip_nonlocal_bind lets sshd bind 10.77.0.2 even if host0 comes up after sshd.
write /etc/sysctl.d/90-agentlab.conf "net.ipv4.ip_forward=0
net.ipv4.ip_nonlocal_bind=1
net.ipv6.conf.all.disable_ipv6=1
net.ipv6.conf.default.disable_ipv6=1
net.ipv6.conf.lo.disable_ipv6=1"

# 4. SSH: key only, no root, only on host0.
write /etc/ssh/sshd_config.d/10-agentlab.conf "ListenAddress 10.77.0.2
AddressFamily inet
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowUsers ops
X11Forwarding no
# ProxyJump may only open the agent's SSH port
PermitOpen 10.66.0.10:22"
sshd -t
if systemctl is-enabled --quiet ssh.socket 2>/dev/null; then   # socket activation would ignore ListenAddress
  systemctl disable ssh.socket; systemctl enable ssh.service
fi
test -s /home/ops/.ssh/authorized_keys || { echo "ERROR: /home/ops/.ssh/authorized_keys is empty; key login would lock you out"; exit 1; }

# 5. Hand networking to systemd-networkd only; remove every other network/firewall manager.
systemctl enable systemd-networkd
systemctl disable nftables.service 2>/dev/null || true    # enabled later, with the real ruleset
for p in ifupdown network-manager connman netplan.io ufw firewalld isc-dhcp-client dhcpcd-base dhcpcd5 systemd-resolved; do
  if dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
    apt-get purge -y -q "$p"; echo "purged $p"
  fi
done
apt-get autoremove -y -q

# 6. .link renames must also apply in early boot.
update-initramfs -u

echo "gw-setup-base: OK. Reboot gw to apply (interfaces become wan0/lan0/host0; sshd only on 10.77.0.2)."
