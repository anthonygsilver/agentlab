# 65-agent-opencode.ps1 - install the pinned OpenCode CLI + system config on the agent VM. Safe to rerun.
# Needs agent internet (latch direct, or mullvad with the tunnel up). Does not need admin.
param([string]$Version = '2.3.2')
$ErrorActionPreference = 'Stop'
$s = 'C:\agentlab\scripts'
function Invoke-Native { & $args[0] @($args | Select-Object -Skip 1); if ($LASTEXITCODE) { throw "$($args -join ' ') failed ($LASTEXITCODE)" } }

# Pinned release: digest comes from the GitHub API for that exact tag (author must be github-actions[bot]).
$rel = Invoke-RestMethod -Headers @{ 'User-Agent' = 'agentlab-setup' } "https://api.github.com/repos/anomalyco/opencode/releases/tags/v$Version"
if ($rel.author.login -ne 'github-actions[bot]' -or $rel.draft -or $rel.prerelease) { throw "unexpected release metadata for v$Version" }
$a = $rel.assets | Where-Object name -eq 'opencode-linux-x64.tar.gz'
if ($a.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw 'no sha256 digest published for opencode-linux-x64.tar.gz' }
$sum = $Matches[1]
"OpenCode v$Version, opencode-linux-x64.tar.gz sha256 $sum"

# Render the system config with the model id llama-server reports (key read from the secrets file, never printed).
$key = [IO.File]::ReadAllText('C:\agentlab\secrets\llama-api-key').Trim()
$id = (Invoke-RestMethod -Uri http://10.77.0.1:8080/v1/models -Headers @{ Authorization = "Bearer $key" }).data[0].id
if (-not $id) { throw 'llama-server reported no model (is it running? start-llama.ps1)' }
$t = Get-Content "$s\agent-opencode.json.template" -Raw
Set-Content -Path "$s\agent-opencode.json" -Encoding ascii -NoNewline -Value ($t.Replace('@MODELKEY@', 'qwen3.6-35b-a3b').Replace('@MODELID@', $id))
"config model id: $id"

Invoke-Native ssh -o BatchMode=yes agent 'install -d -m 700 /home/ops/agentlab-in'
Invoke-Native scp -q -o BatchMode=yes "$s\agent-install-opencode.sh" "agent:/home/ops/agentlab-in/"
Invoke-Native scp -q -o BatchMode=yes "$s\agent-opencode.json" "agent:/home/ops/agentlab-in/opencode.json"
Invoke-Native ssh -o BatchMode=yes agent "sed -i s/\\r$// /home/ops/agentlab-in/agent-install-opencode.sh; sudo -n bash /home/ops/agentlab-in/agent-install-opencode.sh $Version $sum"
