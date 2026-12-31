#Requires -RunAsAdministrator
# 30-create-gw.ps1 - Phase 2 (VirtualBox path): create the gw VM. Safe to rerun while gw is powered off.
$ErrorActionPreference = 'Stop'
$vbm  = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
$vm   = 'gw'
$base = 'C:\agentlab\vms'
$disk = "$base\gw\gw.vdi"
$iso  = 'C:\agentlab\iso\debian\debian-13.8.0-amd64-netinst.iso'
$hostOnly = 'VirtualBox Host-Only Ethernet Adapter'
# Static MACs (VirtualBox OUI 08:00:27).
$mac = @{ wan0 = '080027A70001'; lan0 = '080027A70002'; host0 = '080027A70003' }

function Invoke-Vbm { & $vbm @args; if ($LASTEXITCODE) { throw "VBoxManage $($args -join ' ') failed ($LASTEXITCODE)" } }

$exists = (& $vbm list vms) -match "^`"$vm`" "
if (-not $exists) {
    Invoke-Vbm createvm --name $vm --ostype Debian_64 --basefolder $base --register
}
$state = ((& $vbm showvminfo $vm --machinereadable) | Select-String '^VMState=').ToString()
if ($state -notmatch 'poweroff|aborted') { throw "gw must be powered off to (re)configure ($state)" }

Invoke-Vbm modifyvm $vm --firmware efi --memory 1024 --cpus 1 --ioapic on `
    --graphicscontroller vmsvga --vram 16 --audio-enabled off `
    --usb-ohci off --usb-ehci off --usb-xhci off `
    --clipboard-mode disabled --drag-and-drop disabled --vrde off `
    --boot1 disk --boot2 dvd --boot3 none --boot4 none `
    --autostop-type disabled
# NIC1 wan0: NAT. NIC2 lan0: internal network agentlan. NIC3 host0: host-only (HostLink).
Invoke-Vbm modifyvm $vm --nic1 nat --nictype1 virtio --macaddress1 $mac.wan0 --cableconnected1 on
# NAT must not map 10.0.2.2 to the host's 127.0.0.1. It was ON ("localhostReachable=1") on this VBoxManage-created
# VM. On VirtualBox 7.2.22 `--nat-localhostreachable1 off` does NOT persist (saved as an omitted attribute, read
# back as on), so the effective setting is the NAT driver override below; the modifyvm line is kept but is not
# relied on. The key targets virtio-net instance 0 = NIC1 (wan0, NAT); it must change if NIC1's type/order changes.
# verify-host.ps1 checks the override and the value gw actually booted with (VBox.log).
Invoke-Vbm modifyvm $vm --nat-localhostreachable1 off
Invoke-Vbm setextradata $vm 'VBoxInternal/Devices/virtio-net/0/LUN#0/Config/LocalhostReachable' 0
Invoke-Vbm modifyvm $vm --nic2 intnet --intnet2 agentlan --nictype2 virtio --macaddress2 $mac.lan0 --nicpromisc2 deny --cableconnected2 on
Invoke-Vbm modifyvm $vm --nic3 hostonly --hostonlyadapter3 $hostOnly --nictype3 virtio --macaddress3 $mac.host0 --nicpromisc3 deny --cableconnected3 on

# Storage: SATA, 8 GB dynamic VDI on port 0, DVD on port 1.
if (-not ((& $vbm showvminfo $vm --machinereadable) -match '^storagecontrollername0="SATA"')) {
    Invoke-Vbm storagectl $vm --name SATA --add sata --controller IntelAhci --portcount 2 --bootable on
}
if (-not (Test-Path $disk)) {
    Invoke-Vbm createmedium disk --filename $disk --size 8192 --format VDI --variant Standard
}
Invoke-Vbm storageattach $vm --storagectl SATA --port 0 --device 0 --type hdd --medium $disk
if ((Test-Path $iso) -and (Get-Item $disk).Length -lt 100MB) {   # only while the disk is still blank (not installed)
    Invoke-Vbm storageattach $vm --storagectl SATA --port 1 --device 0 --type dvddrive --medium $iso
}

# UEFI Secure Boot with Microsoft keys (Debian boots via the MS-signed shim).
$ErrorActionPreference = 'Continue'   # listvars fails (expected) until the NVRAM store exists
& $vbm modifynvram $vm listvars *> $null; $noNvram = [bool]$LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($noNvram) {
    Invoke-Vbm modifynvram $vm inituefivarstore
    Invoke-Vbm modifynvram $vm enrollmssignatures
    Invoke-Vbm modifynvram $vm enrollorclpk
}
Invoke-Vbm modifynvram $vm secureboot --enable
"gw created/updated."

