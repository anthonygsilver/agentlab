#Requires -RunAsAdministrator
# reset-agent.ps1 - "revert after every experiment": power off agent, restore snapshot clean-base, start it.
# (VirtualBox equivalent of Stop-VM / Restore-VMSnapshot / Start-VM.)
$ErrorActionPreference = 'Stop'
$vbm = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
function Get-State { (((& $vbm showvminfo agent --machinereadable) | Select-String '^VMState=') -replace '^VMState="|"$','') }

if ((Get-State) -notin 'poweroff','aborted','saved') {
    & $vbm controlvm agent poweroff | Out-Null      # hard power-off: state is being discarded anyway
    for ($i = 0; $i -lt 30 -and (Get-State) -ne 'poweroff'; $i++) { Start-Sleep 1 }
}
& $vbm snapshot agent restore clean-base; if ($LASTEXITCODE) { throw 'snapshot restore failed (does clean-base exist?)' }
& $vbm startvm agent --type headless;     if ($LASTEXITCODE) { throw 'start failed' }
$ErrorActionPreference = 'Continue'   # PS 5.1: redirected ssh stderr during boot must not abort the wait
for ($i = 0; $i -lt 36; $i++) {
    Start-Sleep 5
    ssh -o BatchMode=yes -o ConnectTimeout=5 agent true 2>$null
    if ($LASTEXITCODE -eq 0) { "agent restored to clean-base and reachable."; exit 0 }
}
throw 'agent restored but not reachable over SSH after 3 minutes'
