# PyreEngine -> Claude Code CLI Launcher (qwen4-neon-mythologia5.2)
# Leaves your ~/.claude/settings.json untouched (process-scoped env vars only).
# Auto-starts PyreEngine (-Preset claude) in a separate window if port 8080 is not running.
# Usage:
#   .\pyre-claude.ps1                       (interactive Claude Code in current dir)
#   .\pyre-claude.ps1 -MaxQuality           (uses full 4-bit Q4_K_M + F16 LoRA)
#   .\pyre-claude.ps1 -p "audit src/auth.rs"

param(
    [int]$Port = 8080,
    [string]$ApiKey = "",
    [switch]$Lan,
    [switch]$MaxQuality,
    [switch]$Vision,
    [switch]$NoVision,
    [switch]$NoAutoStart,
    [switch]$Restart,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ClaudeArgs
)

$Root = $PSScriptRoot
$BaseUrl = "http://127.0.0.1:$Port"
$ModelAlias = "PyreEngine/qwen4-neon-mythologia5.2"

function Test-PyreHealth {
    try {
        $r = Invoke-WebRequest -Uri "$BaseUrl/health" -TimeoutSec 2 -UseBasicParsing -ErrorAction Stop
        return ($r.StatusCode -eq 200)
    } catch {
        return $false
    }
}

# Auto-restart stale llama-server if -Restart was requested or it lacks the Claude-safe Jinja template
$chatTpl = Join-Path $Root "templates\qwen4-claude-safe.jinja"
if ((Test-PyreHealth) -and !$NoAutoStart) {
    $stale = $Restart
    if (!$stale -and (Test-Path $chatTpl)) {
        $running = Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match "--port\s+$Port\b" }
        if ($running -and !($running | Where-Object { $_.CommandLine -match "qwen4-claude-safe\.jinja" })) {
            $stale = $true
        }
        if ($Vision -and $running -and !($running | Where-Object { $_.CommandLine -match "--mmproj\b" })) {
            $stale = $true
        }
    }
    if ($stale) {
        Write-Host "Restarting stale PyreEngine server on port $Port to load updated Claude-safe Jinja template..." -ForegroundColor Yellow
        Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match "--port\s+$Port\b" } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 2
    }
}

if (!(Test-PyreHealth)) {
    if ($NoAutoStart) {
        Write-Host "ERROR: PyreEngine is not running on $BaseUrl. Start it first with .\pyre.ps1 -Preset claude" -ForegroundColor Red
        exit 1
    }
    $preset = if ($MaxQuality) { "max-quality" } else { "claude" }
    Write-Host "Starting PyreEngine ($preset) on $BaseUrl in a background window..." -ForegroundColor Cyan
    $pyreScript = Join-Path $Root "pyre.ps1"
    $pyreArgs = @("-NoExit", "-ExecutionPolicy", "Bypass", "-File", "`"$pyreScript`"", "-Preset", $preset, "-Port", "$Port")
    if ($Lan) { $pyreArgs += "-Lan" }
    if ($Vision) { $pyreArgs += "-Vision" }
    if ($NoVision) { $pyreArgs += "-NoVision" }
    Start-Process powershell -ArgumentList $pyreArgs
    Write-Host -NoNewline "Waiting for model load (~9s)" -ForegroundColor Yellow
    $ready = $false
    for ($i = 0; $i -lt 90; $i++) {
        Start-Sleep -Seconds 1
        Write-Host -NoNewline "." -ForegroundColor Yellow
        if (Test-PyreHealth) { $ready = $true; break }
    }
    Write-Host ""
    if (!$ready) {
        Write-Host "ERROR: PyreEngine did not become healthy on $BaseUrl within 90s. Check the PyreEngine window." -ForegroundColor Red
        exit 1
    }
    Write-Host "PyreEngine ready on $BaseUrl!" -ForegroundColor Green
}

# Resolve auth token: explicit -ApiKey > PYRE_API_KEY > ~/.config/pyre/api.key (when server uses --api-key*) > "pyre"
$resolvedToken = $ApiKey
if ([string]::IsNullOrWhiteSpace($resolvedToken) -and ![string]::IsNullOrWhiteSpace($env:PYRE_API_KEY)) {
    $resolvedToken = $env:PYRE_API_KEY.Trim()
}
if ([string]::IsNullOrWhiteSpace($resolvedToken)) {
    $keyFile = Join-Path $env:USERPROFILE ".config\pyre\api.key"
    $running = Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match "--port\s+$Port\b" }
    $serverUsesKey = $Lan -or ($running -and ($running | Where-Object { $_.CommandLine -match "--api-key" }))
    if ($serverUsesKey -and (Test-Path $keyFile)) {
        $resolvedToken = (Get-Content $keyFile -Raw -ErrorAction SilentlyContinue).Trim()
    }
}
if ([string]::IsNullOrWhiteSpace($resolvedToken)) { $resolvedToken = "pyre" }

# Process-scoped env vars for Claude Code CLI -> local llama-server Anthropic /v1/messages endpoint
$env:ANTHROPIC_BASE_URL = $BaseUrl
$env:ANTHROPIC_AUTH_TOKEN = $resolvedToken
$env:ANTHROPIC_API_KEY = ""
$env:ANTHROPIC_MODEL = $ModelAlias
$env:ANTHROPIC_DEFAULT_OPUS_MODEL = $ModelAlias
$env:ANTHROPIC_DEFAULT_SONNET_MODEL = $ModelAlias
$env:ANTHROPIC_DEFAULT_HAIKU_MODEL = $ModelAlias
$env:CLAUDE_CODE_SUBAGENT_MODEL = $ModelAlias
$env:CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1"
$env:CLAUDE_CODE_MAX_OUTPUT_TOKENS = "16384"

Write-Host ""
Write-Host "  PyreEngine -> Claude Code CLI ($ModelAlias)" -ForegroundColor Green
Write-Host "  Endpoint : $BaseUrl  (Anthropic /v1/messages + KV cache normalization)" -ForegroundColor Cyan
Write-Host "  Note     : Your ~/.claude/settings.json is untouched; cloud `claude` works normally." -ForegroundColor DarkGray
Write-Host ""

if ($ClaudeArgs -and $ClaudeArgs.Count -gt 0) {
    & claude @ClaudeArgs
} else {
    & claude
}
