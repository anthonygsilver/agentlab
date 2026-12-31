#Requires -RunAsAdministrator
# 60-agent-setup.ps1 - Phase 3 configure the agent VM over SSH (ProxyJump through gw). Safe to rerun.
# Prereqs: Ubuntu installed on agent, and 55-agent-bootstrap.ps1 done (SSH key and sudo for ops).
param([switch]$NoReboot)
$ErrorActionPreference = 'Stop'
$s = 'C:\agentlab\scripts'
function Invoke-Native { & $args[0] @($args | Select-Object -Skip 1); if ($LASTEXITCODE) { throw "$($args -join ' ') failed ($LASTEXITCODE)" } }

Invoke-Native ssh -o BatchMode=yes agent 'install -d -m 700 /home/ops/agentlab-in'
Invoke-Native scp -q -o BatchMode=yes "$s\agent-setup.sh" 'C:\agentlab\keys\agent_agent_ed25519.pub' 'agent:/home/ops/agentlab-in/'
# llama-server key -> /home/agent/.llama-key (agent-setup.sh installs it 600 agent:agent and shreds the upload)
if (Test-Path 'C:\agentlab\secrets\llama-api-key') {
    Invoke-Native scp -q -o BatchMode=yes 'C:\agentlab\secrets\llama-api-key' 'agent:/home/ops/agentlab-in/llama-api-key'
}
Invoke-Native ssh -o BatchMode=yes agent 'sed -i s/\\r$// /home/ops/agentlab-in/agent-setup.sh; sudo -n bash /home/ops/agentlab-in/agent-setup.sh'

if ($NoReboot) { "Skipping reboot (-NoReboot)."; return }
ssh -o BatchMode=yes agent 'sudo -n systemctl reboot' 2>$null
Start-Sleep 10
$up = $false
$ErrorActionPreference = 'Continue'   # PS 5.1: redirected native stderr is an error record; don't let it abort the wait
for ($i = 0; $i -lt 36 -and -not $up; $i++) {
    Start-Sleep 5
    ssh -o BatchMode=yes -o ConnectTimeout=5 agent true 2>$null; $up = ($LASTEXITCODE -eq 0)
}
$ErrorActionPreference = 'Stop'
if (-not $up) { throw 'agent did not come back over ProxyJump within 3 minutes' }
"agent is back. Next: verify-agent.sh (see README)."
