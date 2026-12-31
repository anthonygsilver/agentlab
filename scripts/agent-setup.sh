#!/bin/bash
# agent-setup.sh - Phase 3 config for the agent VM. Run as root on agent. Safe to rerun.
#   Input: /home/ops/agentlab-in/agent_agent_ed25519.pub (uploaded by 60-agent-setup.ps1)
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
IN=/home/ops/agentlab-in
MAC=08:00:27:a7:00:10
BK=/root/agentlab-backup; install -d -m 700 "$BK"
write() { if [ ! -f "$1" ] || [ "$(cat "$1")" != "$2" ]; then printf '%s\n' "$2" > "$1"; echo "wrote $1"; fi; }

# 0. Hostname agent (in case the installer left something else).
if [ "$(hostname)" != agent ]; then hostnamectl set-hostname agent; echo "hostname set to agent"; fi

# 1. IPv6 off: sysctl + netplan (no RA, no link-local). Static IPv4 matched by MAC.
write /etc/sysctl.d/90-agentlab.conf "net.ipv6.conf.all.disable_ipv6=1
net.ipv6.conf.default.disable_ipv6=1
net.ipv6.conf.lo.disable_ipv6=1"
sysctl -q --system
write /etc/netplan/01-agentlab.yaml "network:
  version: 2
  renderer: networkd
  ethernets:
    agentlan:
      match:
        macaddress: \"$MAC\"
      dhcp4: false
      dhcp6: false
      accept-ra: false
      link-local: []
      addresses: [10.66.0.10/24]
      routes:
        - to: default
          via: 10.66.0.1
      nameservers:
        addresses: [10.64.0.1]"
chmod 600 /etc/netplan/01-agentlab.yaml
for f in /etc/netplan/*.yaml; do               # move (not delete) any other netplan file, e.g. 50-cloud-init.yaml
  [ "$f" = /etc/netplan/01-agentlab.yaml ] && continue
  mv "$f" "$BK/"; echo "moved $f to $BK/"
done
netplan generate

# 2. SSH: key only, no root login. 10- sorts before cloud-init's 50- drop-in, so these values win.
write /etc/ssh/sshd_config.d/10-agentlab.conf "PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowUsers ops agent
X11Forwarding no"
sshd -t

# 3. User agent: passwordless sudo (/etc/sudoers.d/91-agent: the VM is the boundary; egress and
#    LAN blocking live on gw), locked password, host key installed.
id agent >/dev/null 2>&1 || { useradd -m -s /bin/bash agent; echo "created user agent"; }
passwd -l agent >/dev/null
for g in sudo adm lxd admin; do gpasswd -d agent "$g" >/dev/null 2>&1 || true; done
echo 'agent ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/91-agent && chmod 0440 /etc/sudoers.d/91-agent && visudo -c >/dev/null
install -d -m 700 -o agent -g agent /home/agent/.ssh
if [ -f "$IN/agent_agent_ed25519.pub" ]; then
  install -m 600 -o agent -g agent "$IN/agent_agent_ed25519.pub" /home/agent/.ssh/authorized_keys
fi
test -s /home/agent/.ssh/authorized_keys || { echo "ERROR: no key for agent"; exit 1; }

# 3b. llama-server API key for agent (uploaded by 60-agent-setup.ps1). Never printed.
if [ -f "$IN/llama-api-key" ]; then
  install -m 600 -o agent -g agent "$IN/llama-api-key" /home/agent/.llama-key
  shred -u "$IN/llama-api-key"; echo "installed /home/agent/.llama-key (600 agent:agent); upload shredded"
fi

# 4. Packages: only the listed tools (plus netcat/ping already in the server image, used by verify-agent.sh).
#    Built offline first: install only what is missing; with no network, report PENDING-MULLVAD and go on.
PKGS="python3 python3-venv git curl netcat-openbsd iputils-ping"
missing=""
for p in $PKGS; do dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || missing="$missing $p"; done
if [ -z "$missing" ]; then echo "packages: all present ($PKGS)"
elif timeout 10 getent hosts archive.ubuntu.com >/dev/null 2>&1 && apt-get update -q && apt-get install -y -q --no-install-recommends $missing; then echo "installed:$missing"
else echo "PENDING-MULLVAD: packages not installed (no network):$missing"; fi

# 4b. Root filesystem: use the whole volume group (the installer allocates only half of it).
if command -v lvs >/dev/null && [ -e /dev/ubuntu-vg/ubuntu-lv ]; then
  free=$(vgs --noheadings --units b -o vg_free ubuntu-vg | tr -dc 0-9)
  if [ "${free:-0}" -gt $((1024*1024*1024)) ]; then lvextend -q -l +100%FREE /dev/ubuntu-vg/ubuntu-lv; echo "grew ubuntu-lv into free VG space"; fi
  resize2fs /dev/ubuntu-vg/ubuntu-lv 2>&1 | grep -q 'Nothing to do' || echo "grew / filesystem to fill ubuntu-lv"   # online ext4 grow; no-op if already full size
fi

# 5. snapd and cloud-init out.
for p in snapd cloud-init; do
  if dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
    apt-get purge -y -q "$p"; echo "purged $p"
  fi
done
apt-get autoremove -y -q
touch /etc/cloud/cloud-init.disabled 2>/dev/null || true

# 6. Report compilers (should be none).
for c in gcc cc g++ clang make; do command -v "$c" >/dev/null && echo "NOTE: compiler/tool present: $c"; done

echo "agent-setup: OK. Reboot agent to apply netplan/sshd changes."
