#Requires -RunAsAdministrator
# 50-gw-mullvad.ps1 - Phase 2 Mullvad stage, driven from the host. Safe to rerun (also used to rotate the config).
#   Installing a config ENGAGES the Mullvad latch (agentlab-netmode mullvad). Turn it off with Set-AgentNet.ps1 -Mode direct.
#   1. locks down C:\agentlab\secrets, 2. copies mullvad.conf + template + script to gw (0700 dir; never printed),
#   3. runs gw-setup-mullvad.sh as root, 4. reboots gw, 5. runs gw-acceptance.sh.
param([switch]$NoReboot)
$ErrorActionPreference = 'Stop'
$s   = 'C:\agentlab\scripts'
$cfg = 'C:\agentlab\secrets\mullvad.conf'
if (-not (Test-Path $cfg)) { throw "Missing $cfg - save the Mullvad WireGuard config there first." }
& "$s\00-init.ps1" | Out-Null                       # secrets ACL: current user only

function Invoke-Native { & $args[0] @($args | Select-Object -Skip 1); if ($LASTEXITCODE) { throw "$($args -join ' ') failed ($LASTEXITCODE)" } }

& "$s\Set-AgentNet.ps1" -Mode status | Out-Null     # (re)installs agentlab-netmode + the direct ruleset on gw
Invoke-Native ssh -o BatchMode=yes gw 'install -d -m 700 /home/ops/agentlab-in'
Invoke-Native scp -q -o BatchMode=yes $cfg "gw:/home/ops/agentlab-in/mullvad.conf"
Invoke-Native scp -q -o BatchMode=yes "$s\gw-nftables.conf.template" "$s\gw-setup-mullvad.sh" "gw:/home/ops/agentlab-in/"
Invoke-Native ssh -o BatchMode=yes gw 'sed -i s/\\r$// /home/ops/agentlab-in/gw-setup-mullvad.sh /home/ops/agentlab-in/gw-nftables.conf.template; sudo -n bash /home/ops/agentlab-in/gw-setup-mullvad.sh'

if ($NoReboot) { "Skipping reboot (-NoReboot)."; return }
# Through cmd: gw drops the connection while rebooting, and PS 5.1 would turn that ssh stderr line into a terminating
# error under ErrorActionPreference=Stop (2>$null doesn't prevent it), skipping the wait and the acceptance run below.
cmd /c "ssh -o BatchMode=yes gw sudo -n systemctl reboot >nul 2>&1"
"gw rebooting..."
Start-Sleep 5
$up = $false
for ($i = 0; $i -lt 36 -and -not $up; $i++) {
    Start-Sleep 5
    $c = New-Object Net.Sockets.TcpClient
    try { $a = $c.BeginConnect('10.77.0.2', 22, $null, $null); $up = $a.AsyncWaitHandle.WaitOne(3000) -and $c.Connected } catch {} finally { $c.Close() }
}
if (-not $up) { throw 'gw did not come back on 10.77.0.2:22 within 3 minutes' }
Start-Sleep 10   # let wg-quick finish its first handshake
cmd /c "ssh -o BatchMode=yes gw bash -s < $s\gw-acceptance.sh 2>&1"
"acceptance exit code: $LASTEXITCODE"
