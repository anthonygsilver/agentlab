# agentlab-vms.ps1 - start or stop both VMs in the right order. Needs an elevated PowerShell (VirtualBox runs
# elevated on this PC). Safe to rerun.
#   .\agentlab-vms.ps1 -Action start    gw first (wait for SSH on 10.77.0.2), then agent (wait for SSH via gw)
#   .\agentlab-vms.ps1 -Action stop     agent first, then gw (clean shutdown over SSH; ACPI fallback)
#   .\agentlab-vms.ps1                  status
param([ValidateSet('start', 'stop', 'status')][string]$Action = 'status')
$ErrorActionPreference = 'Continue'   # ssh stderr while VMs boot/stop must not abort (PS 5.1)
$vbm = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
$admin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { 'ERROR: run elevated (VirtualBox runs as administrator on this PC).'; exit 1 }

function Get-State($vm) { (((& $vbm showvminfo $vm --machinereadable 2>$null) | Select-String '^VMState=') -replace '^VMState="|"$', '') }
function Test-Ssh($h) { ssh -o BatchMode=yes -o ConnectTimeout=5 $h true 2>$null; return ($LASTEXITCODE -eq 0) }
function Wait-For($what, $test, $seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) { if (& $test) { return $true }; Start-Sleep 3 }
    "ERROR: timed out waiting for $what"; return $false
}
function Stop-Vm($vm) {
    if ((Get-State $vm) -ne 'running') { "$vm is $(Get-State $vm)"; return }
    "stopping $vm ..."
    ssh -o BatchMode=yes -o ConnectTimeout=5 $vm 'sudo -n systemctl poweroff' 2>$null | Out-Null
    if (-not (Wait-For "$vm to power off" { (Get-State $vm) -eq 'poweroff' } 90)) {
        "  clean shutdown over SSH didn't finish; sending ACPI power button"
        & $vbm controlvm $vm acpipowerbutton | Out-Null
        [void](Wait-For "$vm to power off (ACPI)" { (Get-State $vm) -eq 'poweroff' } 60)
    }
    "$vm is $(Get-State $vm)"
}

switch ($Action) {
    'start' {
        foreach ($vm in 'gw', 'agent') {
            if ((Get-State $vm) -ne 'running') {
                "starting $vm ..."
                & $vbm startvm $vm --type headless | Out-Null
                if ($LASTEXITCODE) { "ERROR: could not start $vm"; exit 1 }
            } else { "$vm already running" }
            if (-not (Wait-For "$vm SSH" { Test-Ssh $vm } 180)) { exit 1 }
            "$vm is up (SSH OK)"
        }
        ssh -o BatchMode=yes gw 'sudo -n /usr/local/sbin/agentlab-netmode status'
    }
    'stop' { Stop-Vm 'agent'; Stop-Vm 'gw' }
    'status' { foreach ($vm in 'gw', 'agent') { "{0,-6} {1}" -f $vm, (Get-State $vm) } }
}
exit 0
