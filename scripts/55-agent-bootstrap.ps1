# 55-agent-bootstrap.ps1 - one-time, interactive: give ops@agent its SSH key and passwordless sudo.
# Run in YOUR terminal (it asks for the agent ops password, typed by you; it is never stored or logged).
#  1. Fetches agent's ED25519 host key via gw (the only other machine on agentlan) and checks it against the
#     fingerprint cloud-init printed on agent's console at first boot. Adds it to known_hosts only if it matches.
#  2. Over SSH with your password: installs C:\agentlab\keys\ops_agent_ed25519.pub into ~ops/.ssh/authorized_keys
#     and writes /etc/sudoers.d/90-ops = "ops ALL=(ALL) NOPASSWD:ALL" (0440), checked with visudo -c.
#  3. Verifies key login + sudo -n in batch mode.
# Safe to rerun: skips what is already in place.
#   .\55-agent-bootstrap.ps1 -ConsoleFingerprint 'SHA256:...'      (the ED25519 line on agent's console)
param([Parameter(Mandatory)][ValidatePattern('^SHA256:[A-Za-z0-9+/]{43}$')][string]$ConsoleFingerprint)
$ErrorActionPreference = 'Stop'
$ip = '10.66.0.10'
$kh = "$env:USERPROFILE\.ssh\known_hosts"
$pub = (Get-Content C:\agentlab\keys\ops_agent_ed25519.pub -Raw).Trim()
if ($pub -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+( \S+)?$') { throw 'unexpected public key format' }

# 1. host key
$line = (ssh -o BatchMode=yes gw "ssh-keyscan -t ed25519 $ip 2>/dev/null") | Where-Object { $_ -match "^$([regex]::Escape($ip)) ssh-ed25519 " } | Select-Object -First 1
if (-not $line) { throw "could not fetch agent's host key via gw (is 10.66.0.10 up?)" }
$tmp = [IO.Path]::GetTempFileName(); Set-Content $tmp $line -Encoding ascii
$fp = ((ssh-keygen -lf $tmp) -split ' ')[1]; Remove-Item $tmp
"agent host key (via gw): $fp"
"agent console showed:    $ConsoleFingerprint"
if ($fp -cne $ConsoleFingerprint) {
    throw 'FINGERPRINTS DIFFER - not trusting this key. (If the console value was mis-read, compare by eye and rerun with -ConsoleFingerprint.)'
}
$existing = @(Get-Content $kh -ErrorAction SilentlyContinue | Where-Object { $_ -match "^$([regex]::Escape($ip)) " })
if ($existing.Count -eq 0) { Add-Content $kh $line -Encoding ascii; 'host key added to known_hosts' }
elseif ($existing -contains $line) { 'host key already in known_hosts' }
else { throw "known_hosts already has a DIFFERENT key for $ip - stopping (remove it by hand only if you know why it changed)" }

# 2. key + sudo (interactive: password for ssh, then again for sudo)
$remote = "umask 077; mkdir -p ~/.ssh; grep -qxF '$pub' ~/.ssh/authorized_keys 2>/dev/null || echo '$pub' >> ~/.ssh/authorized_keys; " +
          "chmod 700 ~/.ssh; chmod 600 ~/.ssh/authorized_keys; " +
          "echo 'ops ALL=(ALL) NOPASSWD:ALL' | sudo tee /etc/sudoers.d/90-ops >/dev/null && sudo chmod 0440 /etc/sudoers.d/90-ops && sudo visudo -c"
"--- logging in to agent as ops with your password (then sudo asks once more) ---"
ssh -t -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive agent $remote
if ($LASTEXITCODE) { throw "remote step failed (exit $LASTEXITCODE)" }

# 3. verify
$v = ssh -o BatchMode=yes agent 'sudo -n true && echo key-and-sudo-OK'
if ($v -ne 'key-and-sudo-OK') { throw "verification failed: $v" }
'DONE: ssh agent works with the key, and sudo is passwordless.'
