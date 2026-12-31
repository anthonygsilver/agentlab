#!/bin/bash
# agent-status.sh - read-only state report for the agent VM. Run as ops:  ssh agent bash -s < agent-status.sh
echo "== host / uptime";      hostname; uptime -p
echo "== addresses";          ip -br addr
echo "== routes";             ip route
echo "== dns";                resolvectl dns 2>/dev/null | grep -v ': *$' || grep nameserver /etc/resolv.conf
echo "== ipv6 disabled (all/default/lo)"; cat /proc/sys/net/ipv6/conf/{all,default,lo}/disable_ipv6 | tr '\n' ' '; echo
echo "== netplan files";      ls /etc/netplan
echo "== user agent";         id agent; sudo -n passwd -S agent | awk '{print "password status:", $2}'
echo "== sudo rights for agent"; sudo -n -l -U agent 2>&1 | tail -n 1
echo "== llama key";          sudo -n stat -c '%a %U:%G %s bytes %n' /home/agent/.llama-key
echo "== agent authorized_keys"; sudo -n stat -c '%a %U:%G %n' /home/agent/.ssh /home/agent/.ssh/authorized_keys
echo "== packages"
for p in python3 python3-venv git curl netcat-openbsd iputils-ping snapd cloud-init; do
  s=$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null); case "$s" in *"install ok installed"*) echo "  $p: installed";; *) echo "  $p: NOT installed";; esac
done
echo "== compilers";          for c in gcc cc g++ clang make; do command -v "$c" >/dev/null && echo "  present: $c"; done; echo "  (end)"
echo "== root fs";            df -h / | tail -n 1
echo "== sshd effective";     sudo -n sshd -T 2>/dev/null | grep -E '^(passwordauthentication|permitrootlogin|kbdinteractiveauthentication|allowusers|pubkeyauthentication) '
echo "== listeners";          sudo -n ss -Htlnup | awk '{print "  " $1, $5}' | sort -u
echo "== failed units";       systemctl --failed --no-legend --plain | sed 's/^/  /'; echo "  (end)"
