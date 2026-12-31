#Requires -RunAsAdministrator
# 20-fetch-isos.ps1 - download Debian netinst + Ubuntu Server ISOs, verify GPG signature of the checksum
# files and the SHA256 of each ISO. Safe to rerun (skips/resumes downloads, re-verifies every time).
param([ValidateSet('debian','ubuntu','all')] [string]$Which = 'all')
$ErrorActionPreference = 'Stop'
$iso   = 'C:\agentlab\iso'
$gpg   = "$env:ProgramFiles\Git\usr\bin\gpg.exe"
$gHome = 'C:\agentlab\downloads\gnupg'          # isolated keyring, not the user's
New-Item -ItemType Directory -Force $iso, $gHome | Out-Null

$targets = @(
  @{ id='debian'; base='https://cdimage.debian.org/debian-cd/current/amd64/iso-cd';
     file='debian-13.8.0-amd64-netinst.iso'; sums='SHA256SUMS'; sig='SHA256SUMS.sign';
     fpr='DF9B9C49EAA9298432589D76DA87E80D6294BE9B' },          # Debian CD signing key
  @{ id='ubuntu'; base='https://releases.ubuntu.com/26.04.1';
     file='ubuntu-26.04.1-live-server-amd64.iso'; sums='SHA256SUMS'; sig='SHA256SUMS.gpg';
     fpr='843938DF228D22F7B3742BC0D94AA3F0EFE21092' }           # Ubuntu CD Image Automatic Signing Key (2012)
) | Where-Object { $Which -eq 'all' -or $_.id -eq $Which }

function ConvertTo-MsysPath([string]$p) { '/' + $p.Substring(0,1).ToLower() + ($p.Substring(2) -replace '\\','/') }
function Invoke-Gpg {
    $ErrorActionPreference = 'Continue'   # gpg writes progress to stderr; judge by status output instead
    & $gpg --homedir (ConvertTo-MsysPath $gHome) --batch --no-tty @args 2>&1 | ForEach-Object { "$_" }
}

foreach ($t in $targets) {
    $dir = Join-Path $iso $t.id; New-Item -ItemType Directory -Force $dir | Out-Null
    $sums = Join-Path $dir $t.sums; $sig = Join-Path $dir $t.sig; $img = Join-Path $dir $t.file

    # Checksum list + signature: always refetch (small).
    & curl.exe -fsSL -o $sums "$($t.base)/$($t.sums)"; if ($LASTEXITCODE) { throw "fetch $($t.sums) failed" }
    & curl.exe -fsSL -o $sig  "$($t.base)/$($t.sig)";  if ($LASTEXITCODE) { throw "fetch $($t.sig) failed" }

    # Signing key by full fingerprint from keyserver.ubuntu.com, then pin to that fingerprint.
    $key = Join-Path $gHome "$($t.fpr).asc"
    if (-not (Test-Path $key)) {
        & curl.exe -fsSL -o $key "https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x$($t.fpr)"
        if ($LASTEXITCODE) { throw "key fetch failed for $($t.fpr)" }
    }
    Invoke-Gpg --import (ConvertTo-MsysPath $key) | Out-Null
    $v = Invoke-Gpg --status-fd 1 --verify (ConvertTo-MsysPath $sig) (ConvertTo-MsysPath $sums)
    $valid = $v | Select-String "\[GNUPG:\] VALIDSIG (\S+)" | ForEach-Object { $_.Matches[0].Groups[1].Value }
    $primary = $v | Select-String "\[GNUPG:\] VALIDSIG .* ([0-9A-F]{40})$" | ForEach-Object { $_.Matches[0].Groups[1].Value }
    if (-not $valid -or ($t.fpr -notin (@($valid) + @($primary)))) { $v; throw "$($t.id): GPG signature NOT valid for $($t.fpr)" }
    "$($t.id): GPG signature on $($t.sums) valid (key $($t.fpr))"

    # Expected hash from the signed list.
    $line = Get-Content $sums | Where-Object { $_ -match "^\s*([0-9a-f]{64})\s+\*?$([regex]::Escape($t.file))\s*$" } | Select-Object -First 1
    if (-not $line) { throw "$($t.file) not listed in $($t.sums)" }
    $want = ($line -split '\s+')[0]

    # Download (resumes a partial file), then verify.
    if (-not (Test-Path $img) -or (Get-FileHash $img -Algorithm SHA256).Hash.ToLower() -ne $want) {
        & curl.exe -fsSL --retry 3 -C - -o $img "$($t.base)/$($t.file)"   # quiet: PS 5.1 treats redirected stderr as errors
        if ($LASTEXITCODE -and $LASTEXITCODE -ne 33) { throw "download of $($t.file) failed ($LASTEXITCODE)" }
    }
    $got = (Get-FileHash $img -Algorithm SHA256).Hash.ToLower()
    if ($got -ne $want) { throw "$($t.file): SHA256 mismatch (got $got, want $want)" }
    "$($t.id): $($t.file) SHA256 OK ($([math]::Round((Get-Item $img).Length/1MB)) MB)"
}

