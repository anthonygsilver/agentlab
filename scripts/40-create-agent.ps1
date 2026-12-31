#Requires -RunAsAdministrator
# 40-create-agent.ps1 - Phase 3 (VirtualBox path): create the agent VM. Safe to rerun while agent is powered off.
$ErrorActionPreference = 'Stop'
$vbm  = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
$vm   = 'agent'
$base = 'C:\agentlab\vms'
$disk = "$base\agent\agent.vdi"
$iso  = 'C:\agentlab\iso\ubuntu\ubuntu-26.04.1-live-server-amd64.iso'
$mac  = '080027A70010'   # agent eth on agentlan.

function Invoke-Vbm { & $vbm @args; if ($LASTEXITCODE) { throw "VBoxManage $($args -join ' ') failed ($LASTEXITCODE)" } }

if (-not ((& $vbm list vms) -match "^`"$vm`" ")) {
    Invoke-Vbm createvm --name $vm --ostype Ubuntu_64 --basefolder $base --register
}
$state = ((& $vbm showvminfo $vm --machinereadable) | Select-String '^VMState=').ToString()
if ($state -notmatch 'poweroff|aborted') { throw "agent must be powered off to (re)configure ($state)" }

Invoke-Vbm modifyvm $vm --firmware efi --memory 4096 --cpus 4 --ioapic on `
    --graphicscontroller vmsvga --vram 16 --audio-enabled off `
    --usb-ohci off --usb-ehci off --usb-xhci off `
    --clipboard-mode disabled --drag-and-drop disabled --vrde off `
    --boot1 disk --boot2 dvd --boot3 none --boot4 none `
    --autostop-type disabled
# Single NIC on the internal network only. Promiscuous deny is the closest VirtualBox
# equivalent of Hyper-V DhcpGuard/RouterGuard/MacAddressSpoofing Off (no direct equivalent).
Invoke-Vbm modifyvm $vm --nic1 intnet --intnet1 agentlan --nictype1 virtio --macaddress1 $mac --nicpromisc1 deny --cableconnected1 on
foreach ($n in 2..4) { Invoke-Vbm modifyvm $vm "--nic$n" none }

if (-not ((& $vbm showvminfo $vm --machinereadable) -match '^storagecontrollername0="SATA"')) {
    Invoke-Vbm storagectl $vm --name SATA --add sata --controller IntelAhci --portcount 2 --bootable on
}
if (-not (Test-Path $disk)) {
    Invoke-Vbm createmedium disk --filename $disk --size 40960 --format VDI --variant Standard
}
Invoke-Vbm storageattach $vm --storagectl SATA --port 0 --device 0 --type hdd --medium $disk
if ((Test-Path $iso) -and (Get-Item $disk).Length -lt 100MB) {   # only while the disk is still blank (not installed)
    Invoke-Vbm storageattach $vm --storagectl SATA --port 1 --device 0 --type dvddrive --medium $iso
} else { "ISO not attached (ISO missing, or agent disk already installed)." }

$ErrorActionPreference = 'Continue'   # listvars fails (expected) until the NVRAM store exists
& $vbm modifynvram $vm listvars *> $null; $noNvram = [bool]$LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($noNvram) {
    Invoke-Vbm modifynvram $vm inituefivarstore
    Invoke-Vbm modifynvram $vm enrollmssignatures
    Invoke-Vbm modifynvram $vm enrollorclpk
}
Invoke-Vbm modifynvram $vm secureboot --enable
"agent created/updated."

