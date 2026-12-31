# take-clean-base.ps1 - take the "clean-base" snapshot of both VMs (reset-agent.ps1 restores agent to it).
# Shuts both VMs down cleanly (agent first), snapshots them powered off, starts them again (gw first), and runs
# check-all.ps1. Elevated PowerShell. Safe to rerun: if a VM already has clean-base it is left alone (replacing a
# snapshot means deleting the old one - do that by hand, deliberately).
$ErrorActionPreference = 'Continue'
$vbm = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
$vms = 'gw', 'agent'
$todo = @($vms | Where-Object { -not ((& $vbm snapshot $_ list --machinereadable 2>$null) -match '^SnapshotName[-0-9]*="clean-base"') })
if (-not $todo) { 'both VMs already have clean-base; nothing to do.'; exit 0 }
"taking clean-base of: $($todo -join ', ')"

& "$PSScriptRoot\agentlab-vms.ps1" -Action stop
foreach ($vm in $vms) {
    $st = (((& $vbm showvminfo $vm --machinereadable) | Select-String '^VMState=') -replace '^VMState="|"$', '')
    if ($st -ne 'poweroff') { "ERROR: $vm is '$st', not powered off; no snapshot taken"; exit 1 }
}
$desc = 'agentlab: finished build. ' + (Get-Date -Format 'yyyy-MM-dd HH:mm')
foreach ($vm in $todo) {
    & $vbm snapshot $vm take clean-base --description $desc
    if ($LASTEXITCODE) { "ERROR: snapshot of $vm failed"; exit 1 }
    "$vm : clean-base taken"
}
& "$PSScriptRoot\agentlab-vms.ps1" -Action start
if ($LASTEXITCODE) { 'ERROR: VMs did not come back up'; exit 1 }
& "$PSScriptRoot\check-all.ps1"
exit $LASTEXITCODE
