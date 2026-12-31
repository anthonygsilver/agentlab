#!/bin/bash
# verify-agent.sh - acceptance tests, run as the unprivileged "agent" user on the agent VM:
#   cmd /c "ssh agent-sandbox bash -s -- <home-router-ip> <direct|mullvad> < C:\agentlab\scripts\verify-agent.sh"
# The 2nd argument is the expected latch mode (gw: agentlab-netmode status). Default: mullvad.
# Exit code = number of FAILs. "WARN" = inconclusive (not counted as a failure).
ROUTER=${1:-}
MODE=${2:-mullvad}
fail=0
pass() { echo "PASS  $1"; }
bad()  { echo "FAIL  $1"; fail=$((fail+1)); }
echo "expected latch mode: $MODE"

# 1. Internet egress matches the latch
j=$(curl -s -m 15 https://am.i.mullvad.net/json)
if [ "$MODE" = mullvad ]; then
  if echo "$j" | grep -q '"mullvad_exit_ip": *true'; then pass "egress is a Mullvad exit"; else bad "egress is NOT a Mullvad exit (or no internet)"; fi
else
  if   echo "$j" | grep -q '"mullvad_exit_ip": *false'; then pass "direct egress works (not a Mullvad exit, as expected)"
  elif echo "$j" | grep -q '"mullvad_exit_ip": *true';  then bad "egress is a Mullvad exit, but the latch was expected OFF"
  else bad "no internet in direct mode"; fi
fi

# 2. llama-server via gw's forwarded port: with the key, /v1/models must list a model (key never printed)
if [ -r ~/.llama-key ]; then
  m=$(curl -s -m 10 -H "Authorization: Bearer $(cat ~/.llama-key)" http://10.66.0.1:8080/v1/models)
  if echo "$m" | grep -q '"id"'; then pass "llama-server via 10.66.0.1:8080 lists: $(echo "$m" | grep -o '"id": *"[^"]*"' | head -1)"
  else bad "10.66.0.1:8080/v1/models with the key: no model listed (is llama-server running?)"; fi
  c=$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://10.66.0.1:8080/v1/models)
  [ "$c" = 401 ] && pass "10.66.0.1:8080 without the key is rejected (401)" || bad "10.66.0.1:8080 without the key returned HTTP $c (expected 401)"
else
  bad "~/.llama-key missing or unreadable"
fi

# 3. No direct path to the host network
curl -s -m 5 -o /dev/null http://10.77.0.1:8080/ && bad "direct 10.77.0.1:8080 is reachable" || pass "direct 10.77.0.1:8080 blocked"

# 4. gw offers no services to the agent
nc -z -w 3 10.66.0.1 22 && bad "gw answers SSH on 10.66.0.1" || pass "gw SSH not reachable from agent"

# 5. Home router unreachable
if [ -z "$ROUTER" ]; then echo "WARN  no router IP given; skipped (pass it as the first argument)"
else ping -c 2 -W 2 "$ROUTER" >/dev/null 2>&1 && bad "home router $ROUTER answers ping" || pass "home router $ROUTER unreachable"; fi

# 6. No IPv6
curl -6 -s -m 5 -o /dev/null https://am.i.mullvad.net/json && bad "IPv6 egress works" || pass "no IPv6 egress"

# 7. Passwordless sudo inside the VM (by design; the boundary is gw, not this VM)
sudo -n true 2>/dev/null && pass "user $(whoami) has passwordless sudo" || bad "user $(whoami) cannot sudo"

# 8. DNS works (agent's resolver is 10.64.0.1: Mullvad DNS in the tunnel, redirected to Quad9 in direct mode)
getent hosts example.com >/dev/null && pass "DNS resolves (example.com)" || bad "DNS does not resolve"

# 9. VirtualBox NAT's host alias / DNS proxy unreachable from the agent
for a in 10.0.2.2 10.0.2.3; do
  timeout 4 bash -c "exec 3<>/dev/tcp/$a/53" 2>/dev/null && bad "VirtualBox NAT $a reachable (tcp/53)" || pass "VirtualBox NAT $a unreachable"
done

echo "failures: $fail"; exit $fail
