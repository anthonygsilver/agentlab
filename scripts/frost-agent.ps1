# frost-agent.ps1 - install the "frost" OpenCode agent for the small Frost-Cyber-Mini model (and its web-lookup skill)
# in the agent VM, via agentlab-agentconfig (root, through ops). Safe to rerun: it replaces both with the files in
# C:\agentlab\scripts\frost-agent\ (system.md = the agent's system prompt, skill-web-lookup.md = the skill body).
# In OpenCode press Tab to switch to the "frost" agent (it always uses llama/frost-cyber-mini-q8).
#   .\frost-agent.ps1            install / update
#   .\frost-agent.ps1 -Remove    remove the agent (the web-lookup skill stays; delete it in AgentLab's Setup tab)
param([switch]$Remove, [ValidateSet('on', 'off')][string]$Thinking = 'on', [double]$Temperature = 0.6,
      [string]$Model = 'frost-cyber-mini-q8')
$ErrorActionPreference = 'Stop'
$dir = Join-Path $PSScriptRoot 'frost-agent'
$utf8 = New-Object Text.UTF8Encoding($false)

function Invoke-AgentConfig([string]$sub, $payload) {
    $tmp = [IO.Path]::GetTempFileName()
    try {
        if ($null -ne $payload) { [IO.File]::WriteAllText($tmp, ($payload | ConvertTo-Json -Depth 10 -Compress), $utf8) }
        $out = cmd /c "ssh -o BatchMode=yes agent sudo -n /usr/local/sbin/agentlab-agentconfig $sub < `"$tmp`" 2>&1"
        if ($LASTEXITCODE) { throw "agentlab-agentconfig $sub failed: $($out -join ' ')" }
        $out
    } finally { Remove-Item $tmp -Force }
}

if ($Remove) { Invoke-AgentConfig 'agent-set' @{ id = 'frost'; delete = $true }; return }

# 1) the web-lookup skill: keep every other setting exactly as it is, add/replace this one custom skill
$cur = (Invoke-AgentConfig 'get' $null) -join "`n" | ConvertFrom-Json
$st = $cur.state
$skills = @{}
foreach ($p in $st.customSkills.PSObject.Properties) { $skills[$p.Name] = @{ name = $p.Value.name; description = $p.Value.description; body = $p.Value.body } }
$skills['web-lookup'] = @{
    name = 'web-lookup'
    description = 'URLs that work for looking things up online with webfetch: stock/crypto prices, Wikipedia facts, software versions, CVEs, weather, exchange rates.'
    body = [IO.File]::ReadAllText((Join-Path $dir 'skill-web-lookup.md'), $utf8)
}
$prompts = @{}; foreach ($p in $st.prompts.PSObject.Properties) { $prompts[$p.Name] = $p.Value }
$tools = @{};   foreach ($p in $st.tools.PSObject.Properties)   { $tools[$p.Name] = $p.Value }
$sk = @{};      foreach ($p in $st.skills.PSObject.Properties)  { $sk[$p.Name] = $p.Value }
Invoke-AgentConfig 'set' @{ instructions = $st.instructions; prompts = $prompts; tools = $tools; skills = $sk; customSkills = $skills }

# 2) the agent
Invoke-AgentConfig 'agent-set' @{
    id = 'frost'
    description = 'Frost-Cyber-Mini (4B): short tool-first prompt, 8 tools, web-lookup skill'
    model = "llama/$Model"
    system = [IO.File]::ReadAllText((Join-Path $dir 'system.md'), $utf8)
    denyTools = @('subagent', 'websearch', 'execute', 'question', 'experimental_image_generate')
    onlySkills = @('web-lookup')
    steps = 40
    color = '#4fb3d9'
    # sent with every request of this agent (llama-server request body): sampling + Qwen3.5 thinking on/off
    requestBody = @{ temperature = $Temperature; chat_template_kwargs = @{ enable_thinking = ($Thinking -eq 'on') } }
}
