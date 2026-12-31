#Requires -RunAsAdministrator
# 10-host-network.ps1 - Phase 1 (VirtualBox path): HostLink host-only adapter + firewall. Safe to rerun.
$ErrorActionPreference = 'Stop'
$vbm   = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
$desc  = 'VirtualBox Host-Only Ethernet Adapter'   # VirtualBox's name for the interface
$alias = 'HostLink'                                # Windows connection name we give it

# 1. Find the adapter by description and give it a clear alias.
$ad = Get-NetAdapter | Where-Object InterfaceDescription -eq $desc
if (-not $ad) { throw "Host-only adapter '$desc' not found" }
if ($ad.Name -ne $alias) { Rename-NetAdapter -Name $ad.Name -NewName $alias; $ad = Get-NetAdapter -Name $alias }

# 2. Host IP 10.77.0.1/24 (through VirtualBox so VBoxSVC reapplies the same address), DHCP server off.
& $vbm hostonlyif ipconfig $desc --ip 10.77.0.1 --netmask 255.255.255.0
if ($LASTEXITCODE -ne 0) { throw 'hostonlyif ipconfig failed' }
& $vbm dhcpserver modify --ifname $desc --disable 2>$null | Out-Null

# 3. Unbind IPv6, Client for MS Networks, File and Printer Sharing.
foreach ($c in 'ms_tcpip6','ms_msclient','ms_server') {
    Disable-NetAdapterBinding -Name $alias -ComponentID $c
}

# 4. Only 10.77.0.1, no gateway, no DNS.
Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object IPAddress -ne '10.77.0.1' | Remove-NetIPAddress -Confirm:$false
Get-NetRoute -InterfaceAlias $alias -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Remove-NetRoute -Confirm:$false
Set-DnsClientServerAddress -InterfaceAlias $alias -ResetServerAddresses

# 5. NetBIOS over TCP/IP off (2 = disable) on this adapter only.
$cfg = Get-CimInstance Win32_NetworkAdapterConfiguration | Where-Object SettingID -eq $ad.InterfaceGuid
$r = Invoke-CimMethod -InputObject $cfg -MethodName SetTcpipNetbios -Arguments @{ TcpipNetbiosOptions = [uint32]2 }
if ($r.ReturnValue -notin 0,1) { throw "SetTcpipNetbios returned $($r.ReturnValue)" }

# 6. No NetNat on 10.77.0.0/24; forwarding off on this adapter.
$nat = Get-NetNat -ErrorAction SilentlyContinue | Where-Object InternalIPInterfaceAddressPrefix -like '10.77.0.*'
if ($nat) { throw "A NetNat exists on 10.77.0.0/24 ($($nat.Name)). Remove it or change its range first." }
Set-NetIPInterface -InterfaceAlias $alias -AddressFamily IPv4 -Forwarding Disabled

# 7. Windows Firewall rules scoped to HostLink. Block beats allow, so blocks are complements.
$rules = @(
  @{ Name='agentlab-in-allow-llama-tcp8080'; Direction='Inbound';  Action='Allow'; Protocol='TCP'; LocalPort='8080'; RemoteAddress='10.77.0.2'; LocalAddress='10.77.0.1' },
  @{ Name='agentlab-in-block-tcp-other';     Direction='Inbound';  Action='Block'; Protocol='TCP'; LocalPort='1-8079','8081-65535' },
  @{ Name='agentlab-in-block-udp';           Direction='Inbound';  Action='Block'; Protocol='UDP' },
  @{ Name='agentlab-out-block-tcp-non-ssh';  Direction='Outbound'; Action='Block'; Protocol='TCP'; RemotePort='1-21','23-65535' },
  @{ Name='agentlab-out-block-udp';          Direction='Outbound'; Action='Block'; Protocol='UDP' }
)
foreach ($r in $rules) {
    $p = @{} + $r; $name = $p.Name; $p.Remove('Name')
    $p.InterfaceAlias = $alias; $p.Profile = 'Any'; $p.Enabled = 'True'
    if (Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue) {
        Set-NetFirewallRule -Name $name @p
    } else {
        New-NetFirewallRule -Name $name -DisplayName $name @p | Out-Null
    }
}
"Phase 1 host network configured."
