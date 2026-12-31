# 70-install-llama.ps1 - install the official llama.cpp Windows CUDA build into C:\agentlab\llama.cpp\<build>\.
# Downloads from github.com/ggml-org/llama.cpp releases, checks each zip against the SHA-256 digest GitHub
# publishes for the asset, then extracts. Nothing is installed system-wide. Safe to rerun.
param([string]$Build = 'b12628', [string]$Cuda = '13.5')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$dl   = "C:\agentlab\downloads\llama.cpp-$Build"
$dest = "C:\agentlab\llama.cpp\$Build"
New-Item -ItemType Directory -Force $dl, $dest | Out-Null

$rel = Invoke-RestMethod -Headers @{ 'User-Agent' = 'agentlab-setup' } "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$Build"
if ($rel.author.login -ne 'github-actions[bot]') { throw "unexpected release author: $($rel.author.login)" }
$names = "llama-$Build-bin-win-cuda-$Cuda-x64.zip", "cudart-llama-bin-win-cuda-$Cuda-x64.zip"

foreach ($n in $names) {
    $a = $rel.assets | Where-Object name -eq $n
    if (-not $a) { throw "asset $n not in release $Build" }
    if ($a.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw "no sha256 digest published for $n" }
    $want = $Matches[1]
    $f = Join-Path $dl $n
    if (-not (Test-Path $f) -or (Get-FileHash $f -Algorithm SHA256).Hash.ToLower() -ne $want) {
        & curl.exe -fsSL --retry 3 -o $f $a.browser_download_url
        if ($LASTEXITCODE) { throw "download of $n failed ($LASTEXITCODE)" }
    }
    $got = (Get-FileHash $f -Algorithm SHA256).Hash.ToLower()
    if ($got -ne $want) { throw "$n SHA-256 mismatch (got $got, want $want)" }
    "{0}: SHA-256 OK ({1:N0} MB)" -f $n, ((Get-Item $f).Length / 1MB)
    Expand-Archive -Path $f -DestinationPath $dest -Force
}

$exe = Join-Path $dest 'llama-server.exe'
if (-not (Test-Path $exe)) { $exe = Get-ChildItem $dest -Recurse -Filter llama-server.exe | Select-Object -First 1 -ExpandProperty FullName }
if (-not $exe) { throw 'llama-server.exe not found after extraction' }
"llama-server: $exe"
