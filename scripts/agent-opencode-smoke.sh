#!/bin/bash
# agent-opencode-smoke.sh - OpenCode smoke test, run as the "agent" user:
#   cmd /c "ssh agent-sandbox bash -s < C:\agentlab\scripts\agent-opencode-smoke.sh"
# Asks OpenCode (local model via llama-server) to write and run a small Python script in a fresh scratch dir.
. ~/.bashrc 2>/dev/null   # LLAMA_API_KEY (non-interactive shells return early after the agentlab block)
[ -n "$LLAMA_API_KEY" ] || { echo "FAIL  LLAMA_API_KEY not set"; exit 1; }
D=~/scratch/smoke-$(date +%Y%m%d-%H%M%S); mkdir -p "$D"; cd "$D" || exit 1
echo "scratch dir: $D"
timeout 900 opencode run --standalone --auto \
  'Create a Python file named squares.py that prints the sum of the squares of the integers 1 through 10. Then run it with python3 and tell me exactly what it printed.' \
  < /dev/null   # this script itself arrives on stdin (bash -s): don't let opencode read it
rc=$?
echo "opencode rc=$rc"
echo "--- files:"; ls -l "$D"
if [ -f "$D/squares.py" ]; then
  echo "--- squares.py:"; cat "$D/squares.py"
  out=$(python3 "$D/squares.py"); echo "--- python3 squares.py -> $out"
  [ "$out" = 385 ] && echo "PASS  squares.py prints 385" || echo "FAIL  squares.py printed '$out' (expected 385)"
else
  echo "FAIL  squares.py was not created"
fi
