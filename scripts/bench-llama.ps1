# bench-llama.ps1 - one fixed chat request to llama-server on 10.77.0.1:8080; prints prompt/generation tokens/sec
# (from the server's "timings") and total GPU memory used. Reads the API key from the secrets file; never prints it.
param([int]$MaxTokens = 512)
$ErrorActionPreference = 'Stop'
$key = [IO.File]::ReadAllText('C:\agentlab\secrets\llama-api-key').Trim()
$body = @{
    messages   = @(@{ role = 'user'; content = 'Write a Python function that parses an ISO 8601 date string without using datetime.fromisoformat, with docstring and three doctests. /no_think' })
    max_tokens = $MaxTokens
    stream     = $false
} | ConvertTo-Json -Depth 4
$r = Invoke-RestMethod -Method Post -Uri http://10.77.0.1:8080/v1/chat/completions -ContentType 'application/json' `
        -Headers @{ Authorization = "Bearer $key" } -Body $body -TimeoutSec 600
$t = $r.timings
$vram = [int](nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits)
'prompt: {0} tok @ {1:N1} tok/s | generation: {2} tok @ {3:N1} tok/s | GPU used: {4} MiB ({5:N2} GiB)' -f `
    $t.prompt_n, $t.prompt_per_second, $t.predicted_n, $t.predicted_per_second, $vram, ($vram / 1024)
