#!/bin/bash
# eval.sh - quick reliability check of the "frost" OpenCode agent
#   (run as agent: ssh agent-sandbox bash -s -- N SPY_LAST_CLOSE < eval.sh; the host looks up SPY_LAST_CLOSE)
# Each task has a checkable answer. Chats go to a throwaway data dir, so they don't appear in the chat history.
set -u
N=${1:-3}
export LLAMA_API_KEY="$(cat ~/.llama-key)"
export XDG_DATA_HOME=$(mktemp -d /tmp/frosteval.XXXXXX)
W=~/work/frost-eval; rm -rf "$W"; mkdir -p "$W"; cd "$W"
SPY=${2:?pass the expected SPY last close as the 2nd argument}
REQ=$(curl -s -m 20 https://pypi.org/pypi/requests/json | python3 -c 'import json,sys;print(json.load(sys.stdin)["info"]["version"])' 2>/dev/null)
echo "expected: SPY=$SPY requests=$REQ"
run() { timeout 300 opencode run --standalone --agent frost "$1" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
pass=0; total=0; t0=$(date +%s)
for i in $(seq 1 "$N"); do
  rm -rf "$W"/*; mkdir -p "$W/data"; touch "$W/data/a.txt" "$W/data/b.txt" "$W/data/c.log"
  o=$(run 'What is the latest version of the requests python package?'); total=$((total+1))
  if grep -q "$REQ" <<<"$o"; then pass=$((pass+1)); r=PASS; else r=FAIL; fi; echo "$r version  | $(tail -1 <<<"$o" | cut -c1-120)"
  o=$(run 'What was the last close price of SPY?'); total=$((total+1))
  if grep -q "$SPY" <<<"$o"; then pass=$((pass+1)); r=PASS; else r=FAIL; fi; echo "$r price    | $(tail -1 <<<"$o" | cut -c1-120)"
  o=$(run 'How many files are in the data folder?'); total=$((total+1))
  if grep -qwE '3|three' <<<"$(tail -3 <<<"$o")"; then pass=$((pass+1)); r=PASS; else r=FAIL; fi; echo "$r count    | $(tail -1 <<<"$o" | cut -c1-120)"
  o=$(run 'Create hello.py that prints the first 10 prime numbers, run it, and show me the output.'); total=$((total+1))
  if [ -f hello.py ] && timeout 20 python3 hello.py 2>/dev/null | tr -cs '0-9' ' ' | grep -q '2 3 5 7 11 13 17 19 23 29'; then pass=$((pass+1)); r=PASS; else r=FAIL; fi; echo "$r hello.py | file=$([ -f hello.py ] && echo yes || echo no)"
done
echo "SCORE $pass/$total in $(( $(date +%s) - t0 ))s"
rm -rf "$XDG_DATA_HOME" "$W"
