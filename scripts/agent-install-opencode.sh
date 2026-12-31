#!/bin/bash
# agent-install-opencode.sh - install a pinned OpenCode CLI system-wide on the agent VM. Run as root. Safe to rerun.
#   Args: VERSION SHA256   (SHA-256 of opencode-linux-x64.tar.gz as published on the GitHub release)
#   Input: /home/ops/agentlab-in/opencode.json (rendered from agent-opencode.json.template)
# Binary from github.com/anomalyco/opencode releases -> /opt/opencode/<ver>/, symlink /usr/local/bin/opencode.
# Config -> /etc/opencode/opencode.json (system config: highest precedence, root-owned, agent can't edit).
# Key -> LLAMA_API_KEY exported for user agent from ~/.llama-key (the key itself is never copied or printed).
set -euo pipefail
V=${1:?version}; SUM=${2:?sha256}
IN=/home/ops/agentlab-in
URL="https://github.com/anomalyco/opencode/releases/download/v$V/opencode-linux-x64.tar.gz"
DEST=/opt/opencode/$V

# 1. Binary (pinned, checksum-verified)
if [ -x "$DEST/opencode" ] && [ "$(cat "$DEST/.sha256" 2>/dev/null)" = "$SUM" ]; then
  echo "opencode $V already installed"
else
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  curl -fsSL --retry 3 -o "$T/oc.tgz" "$URL"
  echo "$SUM  $T/oc.tgz" | sha256sum -c --quiet || { echo "ERROR: SHA-256 mismatch for $URL"; exit 1; }
  echo "downloaded + SHA-256 OK: $URL"
  mkdir -p "$T/x"; tar -xzf "$T/oc.tgz" -C "$T/x"
  BIN=$(find "$T/x" -type f -name opencode | head -1)
  [ -n "$BIN" ] || { echo "ERROR: no 'opencode' binary in the archive"; tar -tzf "$T/oc.tgz" | head; exit 1; }
  install -d -m 755 -o root -g root "$DEST"
  install -m 755 -o root -g root "$BIN" "$DEST/opencode"
  echo "$SUM" > "$DEST/.sha256"
  echo "installed $DEST/opencode"
fi
ln -sfn "$DEST/opencode" /usr/local/bin/opencode

# 2. System config
if [ -f "$IN/opencode.json" ]; then
  install -d -m 755 -o root -g root /etc/opencode
  install -m 644 -o root -g root "$IN/opencode.json" /etc/opencode/opencode.json
  rm -f "$IN/opencode.json"
  echo "installed /etc/opencode/opencode.json (644 root)"
fi
test -s /etc/opencode/opencode.json || { echo "ERROR: /etc/opencode/opencode.json missing"; exit 1; }

# 3. LLAMA_API_KEY for agent, sourced from ~/.llama-key, placed ABOVE Ubuntu's interactive-only guard in .bashrc
#    so it is set for ssh commands too (bash sources .bashrc for ssh; .profile sources .bashrc for logins).
RC=/home/agent/.bashrc
MARK='# >>> agentlab: llama-server key for OpenCode'
if ! grep -qF "$MARK" "$RC"; then
  { printf '%s\n' "$MARK" \
      '[ -r "$HOME/.llama-key" ] && export LLAMA_API_KEY="$(cat "$HOME/.llama-key")"' \
      '# <<< agentlab'
    cat "$RC"; } > "$RC.new"
  install -m 644 -o agent -g agent "$RC.new" "$RC"; rm -f "$RC.new"
  echo "added LLAMA_API_KEY export to $RC"
fi
echo "opencode: $(/usr/local/bin/opencode --version 2>&1 | head -1)"
