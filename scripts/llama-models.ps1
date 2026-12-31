# llama-models.ps1 - manage the models llama-server (router mode) can serve, and OpenCode's model list in the VM.
# Source of truth: C:\agentlab\models.json. Generated: C:\agentlab\llama-models.ini (llama-server --models-preset).
# Every model is a preset section named by its short key, so the name the API, OpenCode and AgentLab use is the key.
# Docs: C:\agentlab\downloads\llama.cpp-b12628\server-README.md ("Using multiple models"). No admin needed.
#   .\llama-models.ps1                                   list (add -Json for machine-readable output)
#   .\llama-models.ps1 -Action scan                      find .gguf files already on this PC (all fixed drives + Ollama)
#   .\llama-models.ps1 -Action add -Id user/repo:QUANT   download from Hugging Face through llama-server, then register
#   .\llama-models.ps1 -Action add -File C:\path\model.gguf    use a file already on this PC (never moved or changed)
#        add options: [-Key k] [-Name "..."] [-Context 32768] [-Output 8192] [-NCpuMoe N] [-Temp/-TopP/-TopK/-MinP x]
#   .\llama-models.ps1 -Action remove -Key k [-DeleteFiles]   (-DeleteFiles: only for Hugging Face downloads)
#   .\llama-models.ps1 -Action default -Key k            default model for new OpenCode chats; loads at startup
#   .\llama-models.ps1 -Action load|unload -Key k
#   .\llama-models.ps1 -Action sync                      rewrite the .ini, reload llama-server's list, update OpenCode
# Only one model fits on the GPU at a time (--models-max 1): asking for another one swaps it in (takes ~a minute),
# which interrupts a reply another chat is waiting for.
param(
    [ValidateSet('list', 'scan', 'add', 'remove', 'default', 'load', 'unload', 'sync')][string]$Action = 'list',
    [string]$Id, [string]$File, [string]$Key, [string]$Name,
    [int]$Context = 32768, [int]$Output = 0, [int]$NCpuMoe = -1,
    [string]$Temp, [string]$TopP, [string]$TopK, [string]$MinP,
    [switch]$DeleteFiles, [switch]$Json, [int]$DownloadHours = 6
)
$ErrorActionPreference = 'Stop'
# Any failure: print just the message (AgentLab shows this output as-is) and exit 1.
trap { "ERROR: $($_.Exception.Message)"; exit 1 }
$Registry = 'C:\agentlab\models.json'
$Ini = 'C:\agentlab\llama-models.ini'
$ApiBase = 'http://10.77.0.1:8080'
$KeyFile = 'C:\agentlab\secrets\llama-api-key'

$ReId = '^[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}:[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
# a .gguf file, or an Ollama blob (...\blobs\sha256-<hex>, a GGUF file without the extension)
$ReFile = '^[A-Za-z]:\\[^\r\n;#\[\]"=<>|?*]{1,400}(\.gguf|\\blobs\\sha256-[0-9a-f]{64})$'
$ReKey = '^[a-z0-9][a-z0-9._-]{0,63}$'
$ReName = '^[A-Za-z0-9 ._:()+/-]{1,80}$'
$ReNum = '^-?[0-9]+(\.[0-9]+)?$'
# preset keys the registry may carry per model (values must match $ReNum or 'on'/'off')
$AllowedArgs = 'n-gpu-layers', 'n-cpu-moe', 'fit', 'temp', 'top-p', 'top-k', 'min-p', 'presence-penalty', 'repeat-penalty', 'spec-type', 'spec-draft-n-max'
# spec-type: only these values (draft-mtp = the model's own MTP head; +16% single-stream on Qwen3.6-35B-A3B)
$AllowedSpecTypes = 'none', 'draft-mtp'

function Get-Registry { Get-Content $Registry -Raw -Encoding UTF8 | ConvertFrom-Json }
function Save-Registry($r) {
    $tmp = "$Registry.tmp"
    [IO.File]::WriteAllText($tmp, ($r | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
    Move-Item $tmp $Registry -Force
}
function Find-Model($r, $k) { $r.models | Where-Object { $_.key -eq $k } | Select-Object -First 1 }
function Test-Gguf($path) {
    $fs = [IO.File]::OpenRead($path)
    try { $b = New-Object byte[] 4; [void]$fs.Read($b, 0, 4); [Text.Encoding]::ASCII.GetString($b) -eq 'GGUF' } finally { $fs.Close() }
}

function Invoke-Llama([string]$Method, [string]$Path, $Body) {
    $k = (Get-Content $KeyFile -Raw).Trim()           # read per call; never printed
    $p = @{ UseBasicParsing = $true; Uri = "$ApiBase$Path"; Method = $Method; TimeoutSec = 30
            Headers = @{ Authorization = "Bearer $k" } }
    if ($null -ne $Body) { $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress)); $p.ContentType = 'application/json' }
    try { (Invoke-WebRequest @p).Content | ConvertFrom-Json }
    catch {
        # pass on llama-server's own error message, not just "(400) Bad Request"
        $msg = $_.ErrorDetails.Message
        try { $m = ($msg | ConvertFrom-Json).error.message; if ($m) { $msg = $m } } catch {}
        if ($msg) { throw "llama-server: $msg" } else { throw }
    }
    finally { Remove-Variable k, p -ErrorAction SilentlyContinue }
}

# Optional Hugging Face token (needed only for gated repos). Never printed; llama-server gets it as HF_TOKEN from
# start-llama.ps1, which reads this file inside the launcher so it never appears on a command line.
$HfTokenFile = 'C:\agentlab\secrets\hf-token'
function Get-HfHeaders {
    if (Test-Path $HfTokenFile) { $t = (Get-Content $HfTokenFile -Raw).Trim(); if ($t) { return @{ Authorization = "Bearer $t" } } }
    @{}
}
function Invoke-Hf([string]$Url, [string]$Method = 'GET') {
    $h = Get-HfHeaders
    try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 -Method $Method -Headers $h -MaximumRedirection 0 $Url -ErrorAction Stop }
    catch { $r = $_.Exception.Response; if ($r) { [pscustomobject]@{ StatusCode = [int]$r.StatusCode; Content = $_.ErrorDetails.Message } } else { throw } }
    finally { Remove-Variable h -ErrorAction SilentlyContinue }
}

# Before asking llama-server to download: does the repo exist, is it gated, can we get in, does the quant exist?
function Test-HfRepo([string]$hfId) {
    $repo, $quant = $hfId -split ':', 2
    $page = "https://huggingface.co/$repo"
    $r = Invoke-Hf "https://huggingface.co/api/models/$repo"
    if ($r.StatusCode -eq 401 -or $r.StatusCode -eq 404) { throw "Hugging Face has no public repo '$repo' (check the spelling; private repos aren't supported)." }
    if ($r.StatusCode -ne 200) { throw "Hugging Face answered $($r.StatusCode) for $repo" }
    $info = $r.Content | ConvertFrom-Json
    $ggufs = @($info.siblings.rfilename | Where-Object { $_ -match '\.gguf$' -and $_ -notmatch 'mmproj' })
    if (-not $ggufs) { throw "$repo has no .gguf files - llama.cpp needs a GGUF repo (often named ...-GGUF)." }
    $q = $quant.ToLowerInvariant()
    $match = @($ggufs | Where-Object { $_.ToLowerInvariant().Contains($q) })
    if (-not $match) {
        throw "$repo has no file for quant '$quant'. Files there:`n  " + ($ggufs -join "`n  ") + "`nUse the quant part of a file name, e.g. ${repo}:Q4_K_M"
    }
    $gated = "$($info.gated)" -notin '', 'False', 'false'
    if ($gated) {
        $hasToken = (Get-HfHeaders).Count -gt 0
        if (-not $hasToken) {
            throw ("$repo is GATED: Hugging Face only serves it to signed-in users who accepted its terms. To use it:`n" +
                   "  1. sign in at $page and accept the conditions shown there`n" +
                   "  2. create a read token at https://huggingface.co/settings/tokens`n" +
                   "  3. save it (only the token) as $HfTokenFile`n" +
                   "  4. restart llama-server (AgentLab System tab -> Model -> Restart), then add the model again")
        }
        $f = $match[0]
        $head = Invoke-Hf "https://huggingface.co/$repo/resolve/main/$f" 'HEAD'
        if ($head.StatusCode -in 401, 403) {
            throw "$repo is gated and your Hugging Face token can't download it yet: accept the conditions at $page (signed in as the token's owner), then try again."
        }
        $srv = Get-Process llama-server -ErrorAction SilentlyContinue | Sort-Object StartTime | Select-Object -First 1
        if ($srv -and $srv.StartTime -lt (Get-Item $HfTokenFile).LastWriteTime) {
            throw "Your Hugging Face token is newer than the running llama-server, which therefore doesn't have it. Restart llama-server (AgentLab System tab -> Model -> Restart), then add the model again."
        }
        "  gated repo; your token has access."
    }
    "  found on Hugging Face: $($match -join ', ')"
}
function Get-RouterModels {
    try { @((Invoke-Llama GET '/models' $null).data) }
    catch { throw "llama-server isn't answering /models (not running, or not in router mode: run start-llama.ps1 -Restart). $($_.Exception.Message)" }
}
# llama-server lists Hugging Face downloads under its own spelling of repo:quant (e.g. it drops the "UD-" prefix),
# so compare case-insensitively and ignore that prefix.
function Get-HfNorm([string]$s) { $p = $s.ToLowerInvariant() -split ':', 2; if ($p.Count -lt 2) { return $p[0] }; "$($p[0]):$($p[1] -replace '^ud-', '')" }
function Find-Cached($list, $hfId) { $n = Get-HfNorm $hfId; $list | Where-Object { (Get-HfNorm $_.id) -eq $n } | Select-Object -First 1 }

function Test-Registry($r) {
    $keys = @{}
    foreach ($m in $r.models) {
        if ($m.key -notmatch $ReKey) { throw "bad key '$($m.key)' in models.json" }
        if ($keys[$m.key]) { throw "duplicate key '$($m.key)' in models.json" }; $keys[$m.key] = 1
        if ([bool]$m.id -eq [bool]$m.file) { throw "'$($m.key)': needs exactly one of id (Hugging Face) or file (local)" }
        if ($m.id -and $m.id -notmatch $ReId) { throw "bad id '$($m.id)' in models.json" }
        if ($m.file -and $m.file -notmatch $ReFile) { throw "bad file path for '$($m.key)' in models.json" }
        if ($m.name -notmatch $ReName) { throw "bad name for '$($m.key)' in models.json" }
        if ([int]$m.context -lt 2048 -or [int]$m.output -lt 256 -or [int]$m.output -gt [int]$m.context) { throw "bad context/output for '$($m.key)'" }
        if ($m.args) { foreach ($p in $m.args.PSObject.Properties) {
            if ($AllowedArgs -notcontains $p.Name) { throw "'$($m.key)': setting '$($p.Name)' is not allowed in models.json" }
            if ($p.Name -eq 'spec-type') { if ("$($p.Value)" -notin $AllowedSpecTypes) { throw "'$($m.key)': spec-type must be one of $($AllowedSpecTypes -join ', ')" } }
            elseif ("$($p.Value)" -notmatch $ReNum -and "$($p.Value)" -notin 'on', 'off') { throw "'$($m.key)': bad value for $($p.Name)" } } }
    }
    if (-not (Find-Model $r $r.default)) { throw "default '$($r.default)' is not in models.json" }
}

# Shared settings for every model + one section per model, named by its key.
function Write-Ini($r) {
    Test-Registry $r
    $lines = @('; generated by llama-models.ps1 from C:\agentlab\models.json - edit that instead', 'version = 1', '',
        '[*]', 'jinja = true', 'flash-attn = on', 'cache-type-k = q8_0', 'cache-type-v = q8_0', 'threads = 6',
        'cache-reuse = 256', 'dedup-cache-models = true', '')
    foreach ($m in $r.models) {
        $lines += "[$($m.key)]"
        if ($m.id) { $lines += "hf-repo = $($m.id)" } else { $lines += "model = $($m.file -replace '\\', '/')" }
        $lines += "c = $([int]$m.context)"
        if ($m.args) { foreach ($p in $m.args.PSObject.Properties) { $lines += "$($p.Name) = $($p.Value)" } }
        if ($m.key -eq $r.default) { $lines += 'load-on-startup = true' }
        $lines += ''
    }
    [IO.File]::WriteAllText($Ini, ($lines -join "`r`n"), (New-Object Text.UTF8Encoding($false)))
}

# OpenCode in the VM: providers.llama.models + default model (agentlab-agentconfig models, run as root via ops)
function Sync-OpenCode($r) {
    $payload = @{ default = $r.default; models = @($r.models | ForEach-Object {
        @{ key = $_.key; modelID = $_.key; name = $_.name; context = [int]$_.context; output = [int]$_.output } }) } | ConvertTo-Json -Depth 5 -Compress
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, $payload, (New-Object Text.UTF8Encoding($false)))
    try {
        $out = cmd /c "ssh -o BatchMode=yes agent sudo -n /usr/local/sbin/agentlab-agentconfig models < `"$tmp`" 2>&1"
        if ($LASTEXITCODE) { throw "OpenCode config update failed: $($out -join ' ')" }
        "OpenCode: $($out -join ' ')"
    } finally { Remove-Item $tmp -Force }
}

function Sync-All($r) {
    Write-Ini $r
    "wrote $Ini"
    try { Invoke-Llama GET '/models?reload=1' $null | Out-Null; 'llama-server: model list reloaded' }
    catch { "llama-server: not reachable, it will read the new list when it starts ($($_.Exception.Message))" }
    Sync-OpenCode $r
}

function Get-Progress($e) {
    $done = 0; $total = 0
    if ($e.status.progress) { foreach ($p in $e.status.progress.PSObject.Properties) { $done += [double]$p.Value.done; $total += [double]$p.Value.total } }
    @($done, $total)
}

function Show-List {
    $r = Get-Registry
    $router = @(); $routerError = $null
    try { $router = Get-RouterModels } catch { $routerError = $_.Exception.Message }
    $rows = foreach ($m in $r.models) {
        $e = $router | Where-Object { $_.id -eq $m.key } | Select-Object -First 1
        $st = if ($routerError) { 'server down' } elseif (-not $e) { 'not listed yet' } else { $e.status.value }
        if ($m.file -and -not (Test-Path -LiteralPath $m.file)) { $st = 'file missing' }
        $pct = ''; $dt = Get-Progress $e
        if ($dt[1] -gt 0) { $pct = '{0:N0}%' -f (100 * $dt[0] / $dt[1]) }
        [pscustomobject]@{ default = ($m.key -eq $r.default); key = $m.key; name = $m.name
            source = $(if ($m.id) { $m.id } else { $m.file }); local = [bool]$m.file
            context = [int]$m.context; output = [int]$m.output; status = $st; progress = $pct
            failed = [bool]($e -and $e.status.failed) }
    }
    if ($Json) { @{ models = @($rows); serverError = $routerError } | ConvertTo-Json -Depth 5 -Compress }
    else { $rows | Format-Table @{n=' ';e={ if ($_.default) { '*' } else { '' } }}, key, status, progress, context, source -AutoSize | Out-String -Width 250
           if ($routerError) { "llama-server: $routerError" } }
}

# .gguf files on this PC: every fixed drive, plus Ollama's model store (its blobs are GGUF files without the extension).
function Find-LocalModels {
    $r = Get-Registry
    $known = @($r.models | Where-Object { $_.file } | ForEach-Object { $_.file.ToLowerInvariant() })
    $hfKnown = @($r.models | Where-Object { $_.id } | ForEach-Object {
        $p = $_.id -split ':'; @{ dir = ('models--' + ($p[0] -replace '/', '--')).ToLowerInvariant(); quant = $p[1].ToLowerInvariant() } })
    $found = @{}
    $drives = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { $_.DeviceID + '\' }
    foreach ($d in $drives) {
        $paths = cmd /c "dir /s /b /a-d `"$($d)*.gguf`" 2>nul"
        foreach ($p in $paths) {
            $n = [IO.Path]::GetFileName($p)
            if ($n -match 'mmproj' -or ($n -match '-(\d{5})-of-\d{5}\.gguf$' -and $Matches[1] -ne '00001')) { continue }
            $f = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
            if (-not $f -or $f.Length -lt 50MB) { continue }
            $found[$f.FullName.ToLowerInvariant()] = [pscustomobject]@{ path = $f.FullName; label = $f.BaseName; gb = [math]::Round($f.Length / 1GB, 2) }
        }
    }
    $oll = if ($env:OLLAMA_MODELS) { $env:OLLAMA_MODELS } else { Join-Path $env:USERPROFILE '.ollama\models' }
    if (Test-Path (Join-Path $oll 'manifests')) {
        foreach ($mf in Get-ChildItem (Join-Path $oll 'manifests') -Recurse -File -ErrorAction SilentlyContinue) {
            try {
                $j = Get-Content -LiteralPath $mf.FullName -Raw | ConvertFrom-Json
                $layer = $j.layers | Where-Object { $_.mediaType -eq 'application/vnd.ollama.image.model' } | Select-Object -First 1
                if (-not $layer) { continue }
                $blob = Join-Path $oll ('blobs\' + ($layer.digest -replace ':', '-'))
                if (-not (Test-Path -LiteralPath $blob) -or -not (Test-Gguf $blob)) { continue }
                $rel = $mf.FullName.Substring((Join-Path $oll 'manifests').Length + 1) -split '\\'
                $label = 'ollama: ' + ($rel[-2] + ':' + $rel[-1])
                $found[$blob.ToLowerInvariant()] = [pscustomobject]@{ path = (Get-Item -LiteralPath $blob).FullName; label = $label; gb = [math]::Round($layer.size / 1GB, 2) }
            } catch {}
        }
    }
    foreach ($e in $found.Values) {
        $low = $e.path.ToLowerInvariant()
        $added = $known -contains $low
        foreach ($h in $hfKnown) { if ($low.Contains($h.dir) -and ([IO.Path]::GetFileName($low)).Contains($h.quant)) { $added = $true } }
        $e | Add-Member -NotePropertyName added -NotePropertyValue $added
    }
    @($found.Values | Sort-Object path)
}

function Wait-Download($hfId) {
    $deadline = (Get-Date).AddHours($DownloadHours); $last = ''
    while ((Get-Date) -lt $deadline) {
        Start-Sleep 5
        $e = Find-Cached (Get-RouterModels) $hfId
        if (-not $e) { continue }
        $v = $e.status.value
        if ($v -eq 'downloading') {
            $dt = Get-Progress $e
            $line = if ($dt[1] -gt 0) { 'downloading {0:N2} / {1:N2} GB ({2:N0}%)' -f ($dt[0] / 1GB), ($dt[1] / 1GB), (100 * $dt[0] / $dt[1]) } else { 'downloading...' }
            if ($line -ne $last) { "  $line"; $last = $line }
            continue
        }
        if ($v -eq 'incomplete') { throw "download stopped before finishing (run the same add again to resume)" }
        if ($e.status.failed) { throw "download failed (exit code $($e.status.exit_code))" }
        return
    }
    throw "download still running after $DownloadHours h"
}

switch ($Action) {
    'list' { Show-List }
    'sync' { Sync-All (Get-Registry) }
    'scan' {
        $res = Find-LocalModels
        if ($Json) { ConvertTo-Json -InputObject @($res) -Depth 4 -Compress }
        else { $res | Format-Table @{n='added';e={ if ($_.added) { 'yes' } else { '' } }}, gb, label, path -AutoSize | Out-String -Width 300 }
    }
    'add' {
        if ([bool]$Id -eq [bool]$File) { throw "use either -Id user/repo:QUANT (Hugging Face) or -File C:\path\model.gguf" }
        $r = Get-Registry
        if ($Id) {
            if ($Id -notmatch $ReId) { throw "use -Id user/repo:QUANT, e.g. unsloth/gemma-4-12b-it-GGUF:Q4_K_M" }
            if ($r.models | Where-Object { $_.id -and (Get-HfNorm $_.id) -eq (Get-HfNorm $Id) }) { throw "$Id is already in models.json" }
            $stem = $Id -replace '^[^/]+/', '' -replace '(?i)-GGUF', '' -replace ':', '-'
        } else {
            $File = [IO.Path]::GetFullPath($File)
            if ($File -notmatch $ReFile) { throw "not a usable path: $File (a .gguf file on a local drive; no ; # [ ] = in the path)" }
            if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { throw "no such file: $File" }
            if (-not (Test-Gguf $File)) { throw "$File is not a GGUF file" }
            if ($File -match '\\blobs\\sha256-' -and -not $Name) { throw "an Ollama blob needs -Name (use the label shown by -Action scan)" }
            if ($r.models | Where-Object { $_.file -and $_.file -eq $File }) { throw "$File is already in models.json" }
            $stem = if ($File -match '\\blobs\\sha256-') { $Name -replace '^ollama:\s*', 'ollama-' }
                    else { [IO.Path]::GetFileNameWithoutExtension($File) -replace '-00001-of-\d{5}$', '' }
        }
        if (-not $Key) { $Key = (($stem.ToLowerInvariant() -replace '[^a-z0-9._-]+', '-').Trim('-', '.', '_')); if ($Key.Length -gt 64) { $Key = $Key.Substring(0, 64) } }
        if (-not $Name) { $Name = ($stem -replace '[^A-Za-z0-9 ._:()+/-]', ' ' -replace '-', ' ').Trim(); if ($Name.Length -gt 80) { $Name = $Name.Substring(0, 80) } }
        if (-not $Output) { $Output = [Math]::Min(32768, [int]($Context / 4)) }
        if ($Key -notmatch $ReKey) { throw "bad -Key '$Key' (lowercase letters, digits, . _ -)" }
        if ($Name -notmatch $ReName) { throw "bad -Name (letters, digits, spaces and . _ : ( ) + / - only)" }
        if (Find-Model $r $Key) { throw "key '$Key' is already used" }
        if ($Context -lt 2048 -or $Context -gt 1048576) { throw "-Context must be 2048..1048576" }
        $a = [ordered]@{}
        if ($NCpuMoe -ge 0) { $a['n-gpu-layers'] = '99'; $a['n-cpu-moe'] = "$NCpuMoe" }   # else --fit sizes the GPU offload
        foreach ($pair in @(@('temp', $Temp), @('top-p', $TopP), @('top-k', $TopK), @('min-p', $MinP))) {
            if ($pair[1]) { if ($pair[1] -notmatch $ReNum) { throw "bad value for $($pair[0])" }; $a[$pair[0]] = $pair[1] } }

        if ($Id) {
            $have = Find-Cached (Get-RouterModels) $Id
            if ($have -and $have.status.value -notin 'incomplete', 'downloading') { "$Id is already downloaded." }
            else {
                if (-not $have -or $have.status.value -ne 'downloading') {
                    "checking $Id on Hugging Face..."
                    Test-HfRepo $Id
                    "downloading $Id through llama-server (model file + vision projector if the repo has one)..."
                    $res = Invoke-Llama POST '/models' @{ model = $Id }
                    if (-not $res.success) { throw "llama-server refused the download: $($res | ConvertTo-Json -Compress)" }
                }
                Wait-Download $Id
                'download finished.'
            }
            $entry = [pscustomobject]@{ key = $Key; name = $Name; id = $Id; context = $Context; output = $Output; args = [pscustomobject]$a }
        } else {
            $entry = [pscustomobject]@{ key = $Key; name = $Name; file = $File; context = $Context; output = $Output; args = [pscustomobject]$a }
        }
        $r.models = @($r.models) + $entry
        Test-Registry $r
        Save-Registry $r
        "added '$Key' to models.json"
        Sync-All $r
        "done. In OpenCode pick it with /models; first use loads it (about a minute)."
    }
    'remove' {
        $r = Get-Registry; $m = Find-Model $r $Key
        if (-not $m) { throw "no model '$Key'" }
        if ($r.default -eq $Key) { throw "'$Key' is the default model; make another model the default first" }
        if ($DeleteFiles -and -not $m.id) { throw "-DeleteFiles only deletes Hugging Face downloads; '$Key' is your own file ($($m.file)) and is left alone" }
        try { Invoke-Llama POST '/models/unload' @{ model = $Key } | Out-Null } catch {}
        $r.models = @($r.models | Where-Object { $_.key -ne $Key })
        Save-Registry $r
        "removed '$Key' from models.json"
        Sync-All $r
        if ($DeleteFiles) {
            Start-Sleep 3
            $c = Find-Cached (Get-RouterModels) $m.id
            if (-not $c) { "no downloaded files found for $($m.id)" }
            else {
                $res = Invoke-Llama DELETE ('/models?model=' + [uri]::EscapeDataString($c.id)) $null
                if ($res.success) { "deleted the downloaded files of $($m.id)" } else { "could not delete files: $($res | ConvertTo-Json -Compress)" }
            }
        }
    }
    'default' {
        $r = Get-Registry
        if (-not (Find-Model $r $Key)) { throw "no model '$Key'" }
        $r.default = $Key; Save-Registry $r
        "default model: $Key"
        Sync-All $r
    }
    { $_ -in 'load', 'unload' } {
        if (-not (Find-Model (Get-Registry) $Key)) { throw "no model '$Key'" }
        $res = Invoke-Llama POST "/models/$Action" @{ model = $Key }
        "$Action ${Key}: $(if ($res.success) { 'ok' } else { $res | ConvertTo-Json -Compress })"
        if ($Action -eq 'load') { "(loading takes up to a minute; the list shows 'loaded' when it's ready)" }
    }
}
