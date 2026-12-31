# build-app.ps1 - compile C:\agentlab\app\*.cs into C:\agentlab\AgentLab.exe with the .NET Framework
# compiler that ships with Windows (no SDK, no downloads). Safe to rerun.
# Builds to AgentLab.new.exe first. If AgentLab.exe is running (Windows won't let it be overwritten), the running
# copy is renamed to AgentLab.old-<time>.exe (not deleted) and the new build takes its place.
$ErrorActionPreference = 'Stop'
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { throw "csc.exe not found at $csc" }
$fx = Split-Path $csc
$out = 'C:\agentlab\AgentLab.exe'
$new = 'C:\agentlab\AgentLab.new.exe'
& $csc /nologo /target:winexe /platform:x64 /optimize+ /warn:4 `
    /out:$new /win32manifest:C:\agentlab\app\app.manifest `
    /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll "/r:$fx\System.Web.Extensions.dll" `
    C:\agentlab\app\AgentLab.cs C:\agentlab\app\AgentSetup.cs C:\agentlab\app\ModelsPanel.cs C:\agentlab\app\Workspace.cs
if ($LASTEXITCODE) { throw "build failed ($LASTEXITCODE)" }
try { Move-Item $new $out -Force }
catch {
    $old = 'C:\agentlab\AgentLab.old-{0:yyyyMMdd-HHmmss}.exe' -f (Get-Date)
    Rename-Item $out $old
    Move-Item $new $out
    "AgentLab.exe was in use: the running copy is now $old (close it, then it can be deleted)."
}
Get-Item $out | Select-Object FullName, Length, LastWriteTime
