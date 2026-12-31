# 66-agent-ui-helpers.ps1 - install the AgentLab app's helpers on the agent VM (root-owned):
#   /usr/local/bin/agentlab-chat           open OpenCode in ~/work/<project> (or resume a session)      [runs as agent]
#   /usr/local/bin/agentlab-history        list / export / delete OpenCode sessions as JSON             [runs as agent]
#   /usr/local/sbin/agentlab-agentconfig   prompts, instructions, tools, skills for OpenCode            [root via sudo]
# Safe to rerun. Does not need admin.
$ErrorActionPreference = 'Stop'
$s = 'C:\agentlab\scripts'
function Invoke-Native { & $args[0] @($args | Select-Object -Skip 1); if ($LASTEXITCODE) { throw "$($args -join ' ') failed ($LASTEXITCODE)" } }
Invoke-Native ssh -o BatchMode=yes agent 'install -d -m 700 /home/ops/agentlab-in'
Invoke-Native scp -q -o BatchMode=yes "$s\agent-chat.sh" "$s\agent-history.py" "$s\agent-agentconfig.py" 'agent:/home/ops/agentlab-in/'
Invoke-Native ssh -o BatchMode=yes agent ('cd /home/ops/agentlab-in && sed -i s/\\r$// agent-chat.sh agent-history.py agent-agentconfig.py && ' +
    'bash -n agent-chat.sh && python3 -m py_compile agent-history.py agent-agentconfig.py && ' +
    'sudo -n install -m 755 -o root -g root agent-chat.sh /usr/local/bin/agentlab-chat && ' +
    'sudo -n install -m 755 -o root -g root agent-history.py /usr/local/bin/agentlab-history && ' +
    'sudo -n install -m 755 -o root -g root agent-agentconfig.py /usr/local/sbin/agentlab-agentconfig && ' +
    'rm -rf agent-chat.sh agent-history.py agent-agentconfig.py __pycache__ && echo helpers-installed')
