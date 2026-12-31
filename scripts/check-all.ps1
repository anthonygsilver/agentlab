# check-all.ps1 - run every acceptance check for the current latch mode and print a summary.
#   verify-host.ps1, gw-acceptance.sh (on gw), verify-agent.sh (as agent), kill-switch-test.ps1 (mullvad only)
# -RouterIp: your home router, which gw and agent must NOT reach. Default: this PC's default gateway.
param([string]$RouterIp = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
                           Sort-Object RouteMetric | Select-Object -First 1).NextHop)
$ErrorActionPreference = 'Continue'
if ($RouterIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or $RouterIp -eq '0.0.0.0') { "ERROR: could not find your router's IPv4 address (got '$RouterIp'); pass it with -RouterIp"; exit 1 }
$s = 'C:\agentlab\scripts'
$mode = (ssh -o BatchMode=yes -o ConnectTimeout=5 gw 'cat /etc/agentlab/netmode' 2>$null) -join ''
if ($mode -notin 'direct', 'mullvad') { "ERROR: can't read the latch from gw (is gw running?) got '$mode'"; exit 1 }
"latch mode: $mode"
$results = [ordered]@{}

"`n===== host (verify-host.ps1)"
& "$s\verify-host.ps1"; $results['host'] = $LASTEXITCODE

"`n===== gw (gw-acceptance.sh)"
cmd /c "ssh -o BatchMode=yes gw bash -s -- $RouterIp < $s\gw-acceptance.sh 2>&1"; $results['gw'] = $LASTEXITCODE

"`n===== agent (verify-agent.sh, as agent)"
cmd /c "ssh -o BatchMode=yes agent-sandbox bash -s -- $RouterIp $mode < $s\verify-agent.sh 2>&1"; $results['agent'] = $LASTEXITCODE

if ($mode -eq 'mullvad') {
    "`n===== kill switch (kill-switch-test.ps1)"
    $k = & "$s\kill-switch-test.ps1"; $k
    $results['kill-switch'] = [int](-not (($k -join "`n") -match 'kill-switch test: PASS'))
}

"`n===== SUMMARY ($mode)"
$total = 0
foreach ($k in $results.Keys) { $f = [int]$results[$k]; $total += $f; "{0,-12} {1}" -f $k, $(if ($f -eq 0) { 'PASS' } else { "FAIL ($f)" }) }
if ($total -eq 0) { 'ALL CHECKS PASSED' } else { "$total FAILURE(S)" }
exit $total
