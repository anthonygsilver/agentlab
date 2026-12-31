# Set-AgentNet.ps1 - the Mullvad latch, from the host. Does not need admin.
#   .\Set-AgentNet.ps1                 show the latch (status)
#   .\Set-AgentNet.ps1 -Mode direct    latch OFF: agent internet via your home IP (LAN/router/host still blocked)
#   .\Set-AgentNet.ps1 -Mode mullvad   latch ON: agent internet only through Mullvad; NO internet if the tunnel drops
# The setting survives reboots of gw. Each run also (re)installs agentlab-netmode and the direct ruleset on gw
# from C:\agentlab\scripts (idempotent). Mullvad mode needs a config installed first (50-gw-mullvad.ps1).
param([ValidateSet('status', 'direct', 'mullvad')][string]$Mode = 'status')
$ErrorActionPreference = 'Stop'
$s = 'C:\agentlab\scripts'
function Invoke-Native { & $args[0] @($args | Select-Object -Skip 1); if ($LASTEXITCODE) { throw "$($args -join ' ') failed ($LASTEXITCODE)" } }

Invoke-Native ssh -o BatchMode=yes gw 'install -d -m 700 /home/ops/agentlab-in'
Invoke-Native scp -q -o BatchMode=yes "$s\gw-netmode.sh" "$s\gw-nftables-direct.conf" 'gw:/home/ops/agentlab-in/'
Invoke-Native ssh -o BatchMode=yes gw ('cd /home/ops/agentlab-in && sed -i s/\\r$// gw-netmode.sh gw-nftables-direct.conf && ' +
    'sudo -n /usr/sbin/nft -c -f gw-nftables-direct.conf && ' +
    'sudo -n install -d -m 755 /etc/agentlab && ' +
    'sudo -n install -m 755 -o root -g root gw-netmode.sh /usr/local/sbin/agentlab-netmode && ' +
    'sudo -n install -m 644 -o root -g root gw-nftables-direct.conf /etc/agentlab/nftables-direct.conf && ' +
    'rm -f gw-netmode.sh gw-nftables-direct.conf')

ssh -o BatchMode=yes gw "sudo -n /usr/local/sbin/agentlab-netmode $Mode"
$rc = $LASTEXITCODE
if ($rc) { "agentlab-netmode exit code $rc" }
exit $rc
