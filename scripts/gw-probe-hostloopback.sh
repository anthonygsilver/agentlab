#!/bin/bash
# gw-probe-hostloopback.sh - can gw reach a service bound ONLY to the host's 127.0.0.1, via VirtualBox NAT's
# 10.0.2.2 alias? Needs a test listener on host 127.0.0.1:PORT that logs accepted connections - the host log is
# the ground truth (VirtualBox NAT may complete the guest-side handshake even when it never reaches the host).
# Run:  ssh gw bash -s -- [PORT] [TRIES] < gw-probe-hostloopback.sh
PORT=${1:-18080}; TRIES=${2:-1}
echo "nft tables loaded on gw: $(sudo -n /usr/sbin/nft list tables 2>/dev/null | wc -l)"
for i in $(seq 1 "$TRIES"); do
  if timeout 4 bash -c "exec 3<>/dev/tcp/10.0.2.2/$PORT && printf 'probe-$i\n' >&3 && sleep 1" 2>/dev/null; then
    echo "probe $i: guest-side connect+write OK (check the host listener log to see if it arrived)"
  else
    echo "probe $i: CLOSED/failed"
  fi
done
