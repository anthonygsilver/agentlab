# verify-host.ps1 - Phase 4 host-side checks (VirtualBox path). Read-only. Exit code = number of FAILs.
$fail = 0
function Pass($m) { "PASS  $m" }
function Fail($m) { "FAIL  $m"; $script:fail++ }
function Warn($m) { "WARN  $m" }

# 1. agentlab- firewall rules: all present, enabled, scoped to HostLink
$expected = 'agentlab-in-allow-llama-tcp8080','agentlab-in-block-tcp-other','agentlab-in-block-udp',
            'agentlab-out-block-tcp-non-ssh','agentlab-out-block-udp'
foreach ($n in $expected) {
    $r = Get-NetFirewallRule -Name $n -ErrorAction SilentlyContinue
    if (-not $r) { Fail "firewall rule $n missing"; continue }
    $if = ($r | Get-NetFirewallInterfaceFilter).InterfaceAlias -join ','
    if ($r.Enabled -ne 'True') { Fail "firewall rule $n disabled" }
    elseif ($if -ne 'HostLink') { Fail "firewall rule $n scoped to '$if', not HostLink" }
    else { Pass "firewall rule $n enabled on HostLink" }
}
if ((Get-NetFirewallProfile | Where-Object Enabled -ne 'True')) { Fail 'a Windows Firewall profile is disabled' } else { Pass 'Windows Firewall on for all profiles' }

# 2. HostLink adapter shape
$ip = Get-NetIPAddress -InterfaceAlias HostLink -ErrorAction SilentlyContinue
if (($ip | Measure-Object).Count -eq 1 -and $ip.IPAddress -eq '10.77.0.1' -and $ip.AddressFamily -eq 'IPv4') { Pass 'HostLink has only 10.77.0.1 (IPv4)' } else { Fail "HostLink addresses: $($ip.IPAddress -join ', ')" }
$b = Get-NetAdapterBinding -Name HostLink -ComponentID ms_tcpip6,ms_msclient,ms_server
if ($b | Where-Object Enabled) { Fail "HostLink bindings enabled: $(($b | Where-Object Enabled).ComponentID -join ',')" } else { Pass 'HostLink: IPv6, MS client, file sharing unbound' }
# Forwarding on HostLink must stay Disabled: if it flips, Windows could route gw/agent traffic onto the LAN.
# (VirtualBox build: the adapter is "HostLink"; there is no "vEthernet (HostLink)" on this PC.)
$hl4 = Get-NetIPInterface -InterfaceAlias HostLink -AddressFamily IPv4 -ErrorAction SilentlyContinue
if (-not $hl4) { Fail '!!! HostLink IPv4 interface NOT FOUND - cannot confirm forwarding is off !!!' }
elseif ($hl4.Forwarding -ne 'Disabled') { Fail "!!! IPv4 FORWARDING IS $($hl4.Forwarding.ToString().ToUpper()) ON HostLink - must be Disabled. Fix: Set-NetIPInterface -InterfaceAlias HostLink -AddressFamily IPv4 -Forwarding Disabled !!!" }
else { Pass 'IPv4 forwarding Disabled on HostLink' }
$hl6 = Get-NetIPInterface -InterfaceAlias HostLink -AddressFamily IPv6 -ErrorAction SilentlyContinue
if ($hl6 -and $hl6.Forwarding -ne 'Disabled') { Fail "!!! IPv6 forwarding is $($hl6.Forwarding) on HostLink (IPv6 should be unbound) !!!" }

# Forwarding elsewhere: Windows features such as Virtual Machine Platform turn it on for these adapters; traffic
# from gw/agent arrives on HostLink, where it is off. On any other adapter it is a WARN.
$fwdAccepted = 'Wi-Fi','Ethernet','vEthernet (Default Switch)'
$fwd = Get-NetIPInterface | Where-Object { $_.Forwarding -eq 'Enabled' -and $_.InterfaceAlias -ne 'HostLink' }
foreach ($f in $fwd) {
    if ($f.InterfaceAlias -in $fwdAccepted) { "INFO  forwarding enabled on $($f.InterfaceAlias) $($f.AddressFamily) (accepted)" }
    else { Warn "forwarding enabled on $($f.InterfaceAlias) $($f.AddressFamily) - not in the accepted list" }
}

# 3. gw SSH reachable
if ((Test-NetConnection 10.77.0.2 -Port 22 -WarningAction SilentlyContinue).TcpTestSucceeded) { Pass 'gw 10.77.0.2:22 reachable' } else { Fail 'gw 10.77.0.2:22 not reachable' }

# 3b. gw's NAT must NOT reach the host's 127.0.0.1 via 10.0.2.2. On VirtualBox 7.2.22 the modifyvm setting
#     (--nat-localhostreachable1) doesn't persist, so the effective control is the NAT driver override below.
$vbm   = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
$lrKey = 'VBoxInternal/Devices/virtio-net/0/LUN#0/Config/LocalhostReachable'
$gwInfo = & $vbm showvminfo gw --machinereadable 2>$null
if (-not $gwInfo) { Fail 'gw VM not found in VirtualBox' }
else {
    $mr = { param($k) (($gwInfo | Select-String "^$k=") -replace "^$k=`"?|`"$", '') }
    $ed = (& $vbm getextradata gw $lrKey) -join ''
    if ($ed -eq 'Value: 0') { Pass "gw NAT host-loopback override is 0" }
    else { Fail "!!! gw NAT host-loopback override missing or wrong ('$ed'): gw could reach host 127.0.0.1 via 10.0.2.2. Fix (gw off): VBoxManage setextradata gw `"$lrKey`" 0 !!!" }
    if ((& $mr 'nic1') -eq 'nat' -and (& $mr 'nictype1') -eq 'virtio') { Pass 'gw NIC1 is NAT/virtio (override key targets it)' }
    else { Fail "!!! gw NIC1 is $(& $mr 'nic1')/$(& $mr 'nictype1'), not NAT/virtio: the override key no longer targets the NAT adapter !!!" }
    if ((& $mr 'VMState') -eq 'running') {
        $lines = Get-Content 'C:\agentlab\vms\gw\Logs\VBox.log' -ErrorAction SilentlyContinue
        $i = [Array]::FindIndex([string[]]$lines, [Predicate[string]]{ param($l) $l -match '\[/Devices/virtio-net/0/LUN#0/Config/\]' })
        $boot = $null
        if ($i -ge 0) { for ($j = $i + 1; $j -lt [Math]::Min($lines.Count, $i + 40) -and $lines[$j] -notmatch '\[/'; $j++) { if ($lines[$j] -match 'LocalhostReachable\s+<integer>.*\((\d+)\)') { $boot = $Matches[1]; break } } }
        if ($boot -eq '0') { Pass 'gw booted with NAT LocalhostReachable = 0 (VBox.log)' }
        elseif ($null -eq $boot) { Fail '!!! could not find NAT LocalhostReachable in gw VBox.log for the current boot !!!' }
        else { Fail "!!! gw is RUNNING with NAT LocalhostReachable = $boot (VBox.log): host 127.0.0.1 reachable from gw. Set the override and restart gw !!!" }
    } else { Warn "gw is not running ($(& $mr 'VMState')): can't confirm the value it boots with" }
    "INFO  showvminfo localhostReachable=$(& $mr 'localhostReachable') (misreported on VirtualBox 7.2.22; not used for pass/fail)"
}

# 4. Listeners on 10.77.0.1: only llama-server (TCP 8080). Wildcard listeners are reported as info: they also
#    bind 10.77.0.1, but the agentlab-in-block-* rules drop everything except TCP 8080 from 10.77.0.2.
$tcp = Get-NetTCPConnection -State Listen -LocalAddress 10.77.0.1 -ErrorAction SilentlyContinue
$udp = Get-NetUDPEndpoint -LocalAddress 10.77.0.1 -ErrorAction SilentlyContinue
foreach ($l in $tcp) {
    $p = (Get-Process -Id $l.OwningProcess -ErrorAction SilentlyContinue).ProcessName
    if ($l.LocalPort -eq 8080 -and $p -match 'llama') { Pass "10.77.0.1:8080 TCP -> $p" } else { Fail "unexpected TCP listener 10.77.0.1:$($l.LocalPort) ($p)" }
}
# Windows binds some UDP services (SSDPSRV 1900, QWAVE 2177, ...) on every adapter. They are unreachable from
# gw/agent while both UDP block rules are on; without those rules they'd be exposed, so that case is a FAIL.
$udpBlocked = @('agentlab-in-block-udp','agentlab-out-block-udp' | ForEach-Object { Get-NetFirewallRule -Name $_ -ErrorAction SilentlyContinue } | Where-Object Enabled -eq 'True').Count -eq 2
foreach ($l in $udp) {
    $svc = (Get-CimInstance Win32_Service -Filter "ProcessId=$($l.OwningProcess)" -ErrorAction SilentlyContinue).Name -join ','
    if (-not $svc) { $svc = (Get-Process -Id $l.OwningProcess -ErrorAction SilentlyContinue).ProcessName }
    $m = "UDP 10.77.0.1:$($l.LocalPort) bound by $svc"
    if ($udpBlocked) { Warn "$m (blocked both ways by agentlab-*-block-udp)" } else { Fail "$m and UDP block rules are not both active" }
}
if (-not ($tcp | Where-Object LocalPort -eq 8080)) { Warn 'llama-server is not listening on 10.77.0.1:8080 right now' }
$wild = Get-NetTCPConnection -State Listen -LocalAddress 0.0.0.0 -ErrorAction SilentlyContinue | Sort-Object LocalPort -Unique
"INFO  wildcard (0.0.0.0) TCP listeners, blocked on HostLink by firewall: $(($wild.LocalPort | Sort-Object -Unique) -join ', ')"

"failures: $fail"; exit $fail
