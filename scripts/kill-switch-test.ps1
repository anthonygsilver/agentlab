# kill-switch-test.ps1 - Phase 3 kill-switch test. Stops wg0 on gw, checks the agent has NO internet
# (must fail, not fall back to the home IP), restarts wg0, checks it works again. Always restarts wg0.
$ErrorActionPreference = 'Stop'
$latch = ssh -o BatchMode=yes gw 'cat /etc/agentlab/netmode'
if ($latch -ne 'mullvad') { "SKIP  kill-switch test needs the Mullvad latch ON (current: $latch). Set-AgentNet.ps1 -Mode mullvad"; exit 0 }
$probe ='curl -s -m 10 -o /dev/null https://am.i.mullvad.net/json; echo rc=$?'   # no double quotes: PS 5.1 mangles them in native args
$result = 'FAIL'
try {
    ssh -o BatchMode=yes gw 'sudo -n systemctl stop wg-quick@wg0'; if ($LASTEXITCODE) { throw 'could not stop wg0' }
    "wg0 stopped on gw."
    $down = ssh -o BatchMode=yes agent-sandbox $probe
    "agent with wg0 down: $down"
    if ($down -match 'rc=0') { "FAIL  agent still reached the internet with the tunnel down (kill switch broken)" }
    else { "PASS  agent has no internet with the tunnel down"; $result = 'PASS' }
} finally {
    ssh -o BatchMode=yes gw 'sudo -n systemctl start wg-quick@wg0'
    "wg0 restarted on gw."
}
Start-Sleep 8
$j = ssh -o BatchMode=yes agent-sandbox 'curl -s -m 15 https://am.i.mullvad.net/json'
if (($j -join '') -match '"mullvad_exit_ip": *true') { "PASS  agent egress is Mullvad again" } else { "FAIL  agent egress not back after restart"; $result = 'FAIL' }
"kill-switch test: $result"
