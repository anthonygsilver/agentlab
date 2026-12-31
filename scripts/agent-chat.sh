#!/bin/bash
# agentlab-chat - open OpenCode for the AgentLab app. Installed on the agent VM as /usr/local/bin/agentlab-chat.
# Runs as the "agent" user (ssh -t agent-sandbox agentlab-chat ...).
#   agentlab-chat [PROJECT]              new chat in ~/work/PROJECT (default: scratch); PROJECT = [A-Za-z0-9._-]
#   agentlab-chat DIR                    new chat in DIR (absolute, inside the agent's home; created if missing)
#   agentlab-chat DIR SESSION_ID         resume a session; DIR must be inside the agent's home
set -euo pipefail
[ -n "${LLAMA_API_KEY:-}" ] || { [ -r "$HOME/.llama-key" ] && export LLAMA_API_KEY="$(cat "$HOME/.llama-key")"; }
target=${1:-scratch}
case "$target" in
  /*) dir=$target ;;
  *)  [[ $target =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { echo "invalid project name: $target"; exit 2; }
      dir=$HOME/work/$target ;;
esac
real=$(realpath -m -- "$dir")
[[ $real == "$HOME" || $real == "$HOME"/* ]] || { echo "refusing directory outside $HOME: $real"; exit 2; }
mkdir -p -- "$real"; cd -- "$real"
printf '\033]0;Agent: %s\007' "${real#"$HOME"/}"
if [ -n "${2:-}" ]; then
  [[ $2 =~ ^ses_[A-Za-z0-9]{8,64}$ ]] || { echo "invalid session id"; exit 2; }
  exec opencode --session "$2"
else
  exec opencode
fi
