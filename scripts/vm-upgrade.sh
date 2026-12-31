#!/bin/bash
# vm-upgrade.sh - apt update + upgrade on gw or agent (as ops, passwordless sudo). Repairs an interrupted dpkg first.
#   cmd /c "ssh <gw|agent> bash -s < C:\agentlab\scripts\vm-upgrade.sh"
export DEBIAN_FRONTEND=noninteractive
echo "== $(hostname): dpkg audit before"; a=$(sudo -n dpkg --audit); [ -z "$a" ] && echo "  clean" || { echo "$a" | head -20; sudo -n dpkg --configure -a; }
sudo -n apt-get update -q >/dev/null || { echo "apt-get update FAILED"; exit 1; }
sudo -n apt-get -y -q -f -o Dpkg::Options::=--force-confold install >/tmp/upgrade.log 2>&1
sudo -n apt-get -y -q -o Dpkg::Options::=--force-confold upgrade >>/tmp/upgrade.log 2>&1; rc=$?
grep -E 'upgraded,' /tmp/upgrade.log | tail -n 1
echo "upgrade rc=$rc"
echo "== dpkg audit after"; a=$(sudo -n dpkg --audit); [ -z "$a" ] && echo "  clean" || echo "$a" | head -20
echo "reboot-required: $(test -f /var/run/reboot-required && cat /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ' || echo no)"
exit $rc
