#Requires -RunAsAdministrator
# 00-init.ps1 - create the agentlab folder layout and lock down secrets\. Safe to rerun.
$ErrorActionPreference = 'Stop'
$root = 'C:\agentlab'
foreach ($d in 'scripts','secrets','iso','vms','downloads','keys') {
    New-Item -ItemType Directory -Force -Path (Join-Path $root $d) | Out-Null
}

$notes = Join-Path $root 'NOTES.md'
if (-not (Test-Path $notes)) {
    Set-Content -Path $notes -Encoding utf8 -Value "# agentlab build log`r`n"
}

# secrets\: remove inherited ACEs, grant only the current user full control.
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$sec = Join-Path $root 'secrets'
& icacls $sec /inheritance:r /grant:r "${me}:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed on $sec" }
Get-ChildItem $sec -File -ErrorAction SilentlyContinue | ForEach-Object {
    # strip inherited ACEs and any explicit Administrators/SYSTEM grants: current user only
    & icacls $_.FullName /inheritance:r /grant:r "${me}:F" /remove:g '*S-1-5-32-544' '*S-1-5-18' | Out-Null
}
& icacls $sec

# keys\: SSH key pairs for ops@gw / ops@agent / agent@agent. Same lockdown (OpenSSH also requires it).
$keys = Join-Path $root 'keys'
& icacls $keys /inheritance:r /grant:r "${me}:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed on $keys" }
Get-ChildItem $keys -File -ErrorAction SilentlyContinue | ForEach-Object {
    & icacls $_.FullName /inheritance:r /grant:r "${me}:F" | Out-Null
}
& icacls $keys
