# PyreEngine — High-Speed AMD RDNA 4 (ROCm) Runner & Auto-Tuner for Qwen4-35B-A3B + Mythologia 5.2
# Benchmarked live on AMD RX 9060 XT 16 GB:
#   - Mythologia 5.2 Claude Code Preset (64K ctx, Q8_0 LoRA, Q4_0 KV, DFlash Q8_0): 66.0 tok/s fresh cyber | 101.0 tok/s edit (8.4s load)
#   - Mythologia 5.2 Turbo Preset (32K ctx, Q8_0 LoRA, Q8_0 KV, DFlash Q8_0)      : 61.7 tok/s fresh cyber | 103.2 tok/s edit (362 PP)
#   - Base AD-IQ2_XS (-NoLora, 32K F16 KV, DFlash Q8_0)                           : 142.8 tok/s code (7.6s load, 12.64 GiB VRAM)
#   - Spilled Q4_K_M (Q4 KV + MoE Cache + DFlash Q4_K_M)                          : 96.6 tok/s (88.3 tok/s with Q8 KV)
# Serves BOTH OpenAI (/v1/chat/completions) AND native Anthropic (/v1/messages for Claude Code CLI) + Web UI (http://127.0.0.1:8080)

param(
    [ValidateSet("auto", "claude", "turbo", "max-quality")]
    [string]$Preset = "auto",
    [string]$Model = "",
    [string]$ServerBin = "",
    [string]$DraftModel = "",
    [string]$Lora = "",            # Auto-detects mythologia5.2 LoRA if present; pass -NoLora to disable
    [string]$Mmproj = "",          # Auto-detects local mmproj-Qwen4-35B-A3B-*.gguf if present; pass -NoVision to disable
    [string]$BindHost = "127.0.0.1", # Bind address (use -Lan or 0.0.0.0 for LAN + Tailscale access)
    [int]$Port = 8080,
    [string]$ApiKey = "",          # Optional API token (auto-generated into ~\.config\pyre\api.key when -Lan is used)
    [int]$Ctx = 0,                 # 0 = Auto (65536 for -Preset claude, 32768 for turbo/auto/max-quality)
    [int]$VramReserveMiB = 0,      # 0 = Auto-detect Windows WDDM VRAM used by desktop/browser/games + 768 MiB cushion (min 1280)
    [int]$Ubatch = 0,              # 0 = Auto (1024 for Full-VRAM mode, 512 for Spilled MoE-Cache mode)
    [switch]$Lan,                  # Bind 0.0.0.0 + enforce API key auth (for LAN, Tailscale, Mac, CTF tools)
    [switch]$NoApiKey,             # Explicitly disable API key auth (not recommended with -Lan)
    [switch]$QualityKV,            # Force q8_0 KV cache
    [switch]$UseMTP,               # Use embedded Qwen4 MTP head (n=2) instead of DFlash2
    [switch]$NoDFlash,             # Disable speculative decoding completely
    [switch]$NoLora,               # Disable auto-loading local Mythologia 5.2 LoRA
    [switch]$Vision,               # Force-enable vision (auto-downloads mmproj-Qwen4-35B-A3B-F16.gguf if missing)
    [switch]$VisionGpu,            # Offload mmproj to GPU VRAM (default keeps mmproj on CPU -> 0 MB VRAM cost)
    [switch]$NoVision              # Disable vision projector even if local mmproj is present
)

$Root = $PSScriptRoot
$ModelsDir = Join-Path $Root "models"
$WebUiDir  = Join-Path $Root "webui"
$ChatTpl   = Join-Path $Root "templates\qwen4-claude-safe.jinja"
New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

# Apply preset & network defaults
if ($Lan) {
    $BindHost = "0.0.0.0"
}
if ($Ctx -le 0) {
    $Ctx = if ($Preset -eq "claude") { 65536 } else { 32768 }
}
if ($Preset -eq "max-quality") {
    $QualityKV = $true
}

# API key setup: auto-generate/load ~/.config/pyre/api.key whenever exposing beyond localhost (or when -ApiKey / PYRE_API_KEY is set)
$isNetworkExposed = ($BindHost -ne "127.0.0.1" -and $BindHost -ne "localhost")
$keyDir  = Join-Path $env:USERPROFILE ".config\pyre"
$keyFile = Join-Path $keyDir "api.key"
$useApiKeyFile = $false
if (!$NoApiKey) {
    if ([string]::IsNullOrWhiteSpace($ApiKey) -and ![string]::IsNullOrWhiteSpace($env:PYRE_API_KEY)) {
        $ApiKey = $env:PYRE_API_KEY.Trim()
    }
    if (![string]::IsNullOrWhiteSpace($ApiKey)) {
        New-Item -ItemType Directory -Force -Path $keyDir | Out-Null
        [System.IO.File]::WriteAllText($keyFile, ($ApiKey.Trim() + "`n"), (New-Object System.Text.UTF8Encoding($false)))
        $useApiKeyFile = $true
    } elseif ($isNetworkExposed) {
        New-Item -ItemType Directory -Force -Path $keyDir | Out-Null
        if (!(Test-Path $keyFile) -or [string]::IsNullOrWhiteSpace((Get-Content $keyFile -Raw -ErrorAction SilentlyContinue))) {
            $bytes = New-Object byte[] 24
            [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
            $hex = -join ($bytes | ForEach-Object { $_.ToString("x2") })
            $genKey = "pyre-$hex"
            [System.IO.File]::WriteAllText($keyFile, ($genKey + "`n"), (New-Object System.Text.UTF8Encoding($false)))
            & icacls $keyFile /inheritance:r /grant:r "${env:USERNAME}:(R,W)" 2>&1 | Out-Null
        }
        $useApiKeyFile = $true
    }
}

# 1. Locate ROCm llama-server.exe (Unsloth Studio prebuilt or PATH)
if ([string]::IsNullOrWhiteSpace($ServerBin)) {
    $binCandidates = @(
        (Join-Path $env:USERPROFILE ".unsloth\llama.cpp\build\bin\Release\llama-server.exe"),
        (Join-Path $Root "bin\llama-server.exe")
    )
    foreach ($b in $binCandidates) {
        if (Test-Path $b) { $ServerBin = $b; break }
    }
    if ([string]::IsNullOrWhiteSpace($ServerBin)) {
        $cmd = Get-Command "llama-server.exe" -ErrorAction SilentlyContinue
        if ($cmd) { $ServerBin = $cmd.Source }
    }
}

if ([string]::IsNullOrWhiteSpace($ServerBin) -or !(Test-Path $ServerBin)) {
    Write-Host "ERROR: llama-server.exe not found." -ForegroundColor Red
    Write-Host "Install Unsloth Studio (which bundles ROCm llama-server with gfx1200 kernels) or pass -ServerBin <path>." -ForegroundColor Yellow
    exit 1
}

# 2. Auto-discover best Qwen4-35B-A3B GGUF
if ([string]::IsNullOrWhiteSpace($Model)) {
    $hfHub = Join-Path $env:USERPROFILE ".cache\huggingface\hub"
    if ($Preset -eq "max-quality" -and (Test-Path $hfHub)) {
        # Prefer full Q4_K_M (~21 GB) in max-quality preset
        $q4Found = Get-ChildItem -Path $hfHub -Recurse -Filter "*Qwen4-35B-A3B*Q4_K_M*.gguf" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '00002-of-|mmproj|ngram|dflash|mtp-' } |
            Sort-Object Length -Descending | Select-Object -First 1
        if ($q4Found) { $Model = $q4Found.FullName }
    }
    if ([string]::IsNullOrWhiteSpace($Model)) {
        $localPreferred = @(
            (Join-Path $ModelsDir "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ2_XS\Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf"),
            (Join-Path $ModelsDir "Heretic-v2-Qwen4-35B-A3B-GSQ-RCO-IQ2_S\Qwen4-35B-A3B-Uncensored-Heretic-v2-GSQ-RCO-IQ2_S-00001-of-00002.gguf"),
            (Join-Path $ModelsDir "Abiray-Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S\Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S-00001-of-00002.gguf"),
            (Join-Path $ModelsDir "ISTA-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS\Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"),
            (Join-Path $ModelsDir "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ3_S\Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00001-of-00002.gguf")
        )
        foreach ($c in $localPreferred) {
            if (Test-Path $c) { $Model = $c; break }
        }
    }
    if ([string]::IsNullOrWhiteSpace($Model) -and (Test-Path $hfHub)) {
        $found = Get-ChildItem -Path $hfHub -Recurse -Filter "*Qwen4-35B-A3B*.gguf" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '00002-of-|mmproj|ngram|dflash|mtp-' } |
            Sort-Object Length -Descending |
            Select-Object -First 1
        if ($found) { $Model = $found.FullName }
    }
}

if ([string]::IsNullOrWhiteSpace($Model) -or !(Test-Path $Model)) {
    Write-Host "ERROR: No Qwen4-35B-A3B GGUF model found." -ForegroundColor Red
    Write-Host "Run .\download_models.ps1 to download a 16GB-optimized Qwen4-35B-A3B model, or pass -Model <path>." -ForegroundColor Yellow
    exit 1
}

$modelGB    = [math]::Round((Get-Item $Model).Length / 1GB, 2)
$isFullVram = ($modelGB -le 15.0)

# 2b. Auto-discover local Mythologia 5.2 LoRA (Q8_0 for 16GB Full-VRAM zero-spill; F16 for max-quality)
if (!$NoLora -and [string]::IsNullOrWhiteSpace($Lora)) {
    $loraCandidates = if ($Preset -eq "max-quality") {
        @(
            (Join-Path $Root "mythologia52\qwen4-neon-mythologia5.2-lora-f16.gguf"),
            (Join-Path $ModelsDir "qwen4-neon-mythologia5.2-lora-f16.gguf"),
            (Join-Path $Root "mythologia52\qwen4-neon-mythologia5.2-lora-q8_0.gguf"),
            (Join-Path $ModelsDir "qwen4-neon-mythologia5.2-lora-q8_0.gguf")
        )
    } else {
        @(
            (Join-Path $Root "mythologia52\qwen4-neon-mythologia5.2-lora-q8_0.gguf"),
            (Join-Path $ModelsDir "qwen4-neon-mythologia5.2-lora-q8_0.gguf"),
            (Join-Path $Root "mythologia52\qwen4-neon-mythologia5.2-lora-f16.gguf"),
            (Join-Path $ModelsDir "qwen4-neon-mythologia5.2-lora-f16.gguf")
        )
    }
    foreach ($lc in $loraCandidates) {
        if (Test-Path $lc) { $Lora = $lc; break }
    }
}
$hasLora = (![string]::IsNullOrWhiteSpace($Lora))
$modelAlias = if ($hasLora -and $Lora -match "mythologia") { "PyreEngine/qwen4-neon-mythologia5.2" } else { "PyreEngine/Qwen4-35B-A3B" }

# 2c. Auto-discover Qwen4-35B-A3B Vision projector (mmproj); runs on CPU RAM by default (0 MB VRAM cost)
if (!$NoVision -and [string]::IsNullOrWhiteSpace($Mmproj)) {
    $mmCandidates = @(
        (Join-Path $ModelsDir "mmproj-Qwen4-35B-A3B-F16.gguf"),
        (Join-Path $ModelsDir "mmproj-Qwen4-35B-A3B-BF16.gguf"),
        (Join-Path $ModelsDir "mmproj-F16.gguf"),
        (Join-Path $ModelsDir "mmproj-BF16.gguf")
    )
    foreach ($mc in $mmCandidates) {
        if (Test-Path $mc) { $Mmproj = $mc; break }
    }
    if ($Vision -and [string]::IsNullOrWhiteSpace($Mmproj)) {
        $Mmproj = Join-Path $ModelsDir "mmproj-Qwen4-35B-A3B-F16.gguf"
        Write-Host "Vision projector not found; downloading mmproj-Qwen4-35B-A3B-F16.gguf (858 MB)..." -ForegroundColor Yellow
        & curl.exe -L -C - --retry 5 --retry-delay 3 -o $Mmproj "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/mmproj-Qwen4-35B-A3B-F16.gguf"
    }
}
$hasVision = (!$NoVision -and ![string]::IsNullOrWhiteSpace($Mmproj))

# 3. Locate DFlash2 drafter (Full-VRAM prefers Q8_0; Spilled MoE prefers Q4_K_M for larger expert cache)
if (!$NoDFlash -and !$UseMTP -and [string]::IsNullOrWhiteSpace($DraftModel)) {
    $dQ8 = Join-Path $ModelsDir "dflash-Qwen4-35B-A3B-Q8_0.gguf"
    $dQ4 = Join-Path $ModelsDir "dflash-Qwen4-35B-A3B-Q4_K_M.gguf"
    if ($isFullVram -and (Test-Path $dQ8)) {
        $DraftModel = $dQ8
    } elseif (Test-Path $dQ4) {
        $DraftModel = $dQ4
    } elseif (Test-Path $dQ8) {
        $DraftModel = $dQ8
    } else {
        $DraftModel = if ($isFullVram) { $dQ8 } else { $dQ4 }
        $dName = Split-Path $DraftModel -Leaf
        Write-Host "DFlash2 drafter not found; downloading $dName..." -ForegroundColor Yellow
        & curl.exe -L -C - --retry 3 -o $DraftModel "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/MTP/$dName"
    }
}

# Clear conflicting spec env var in this process
Remove-Item Env:LLAMA_ARG_SPEC_TYPE -ErrorAction SilentlyContinue

# 4. Dynamic Windows WDDM Auto-Reserve: measure VRAM already held by other apps (games, browser, DWM)
#    so llama-server never crosses the physical 16 GB boundary and triggers silent WDDM RAM paging.
$otherVramMiB = 0
$topConsumer = ""
if ($VramReserveMiB -le 0) {
    try {
        $samples = (Get-Counter '\GPU Process Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples
        $topBytes = 0
        foreach ($s in $samples) {
            if ($s.CookedValue -lt 5MB) { continue }
            $m = [regex]::Match($s.InstanceName, 'pid_(\d+)')
            $pName = ""
            if ($m.Success) {
                $p = Get-Process -Id ([int]$m.Groups[1].Value) -ErrorAction SilentlyContinue
                if ($p) { $pName = $p.ProcessName }
            }
            if ($pName -eq "llama-server") { continue }
            $otherVramMiB += ($s.CookedValue / 1MB)
            if ($s.CookedValue -gt $topBytes) {
                $topBytes = $s.CookedValue
                $topConsumer = if ($pName) { "$pName ($([math]::Round($s.CookedValue/1MB)) MiB)" } else { "" }
            }
        }
    } catch {}
    $VramReserveMiB = [math]::Max(1280, [int]([math]::Ceiling($otherVramMiB + 768)))
    if ($VramReserveMiB -gt 4096) { $VramReserveMiB = 4096 }
}

if ($Ubatch -le 0) {
    $Ubatch = if ($isFullVram) { 1024 } else { 512 }
}

# 5. Smart VRAM-safe KV selection (verified against RX 9060 XT 16 GB WDDM cliff)
if ($QualityKV) {
    $kvType = "q8_0"
} elseif ($isFullVram -and !$hasLora -and $Ctx -le 65536) {
    $kvType = "f16"
} elseif ($isFullVram -and $hasLora -and $Ctx -le 32768) {
    $kvType = "q8_0"
} else {
    $kvType = "q4_0"
}

$argsList = @(
    "-m", $Model,
    "--alias", $modelAlias,
    "--host", $BindHost,
    "--port", "$Port",
    "--parallel", "1",
    "-c", "$Ctx",
    "--flash-attn", "on",
    "-ctk", $kvType,
    "-ctv", $kvType,
    "--load-mode", "none",
    "--lazy-mode", "on",
    "--fit", "on",
    "--fit-ctx", "$Ctx",
    "--fit-target", "$VramReserveMiB",
    "--cache-ram", "512",
    "--ubatch-size", "$Ubatch",
    "--jinja"
)

if ($useApiKeyFile) {
    $argsList += @("--api-key-file", $keyFile)
}

if (Test-Path (Join-Path $WebUiDir "index.html")) {
    $argsList += @("--path", $WebUiDir)
}

if (Test-Path $ChatTpl) {
    $argsList += @("--chat-template-file", $ChatTpl)
}

if ($hasLora) {
    if (!(Test-Path $Lora)) {
        Write-Host "ERROR: LoRA adapter not found: $Lora" -ForegroundColor Red
        exit 1
    }
    $argsList += @("--lora", $Lora)
}

if ($hasVision) {
    if (!(Test-Path $Mmproj)) {
        Write-Host "ERROR: Vision mmproj file not found: $Mmproj" -ForegroundColor Red
        exit 1
    }
    $argsList += @("--mmproj", $Mmproj)
    if (!$VisionGpu) {
        $argsList += @("--no-mmproj-offload")
    }
}

Write-Host ""
Write-Host "  ____                  _____             _             " -ForegroundColor Red
Write-Host " |  _ \ _   _ _ __ ___ | ____|_ __   __ _(_)_ __   ___  " -ForegroundColor Red
Write-Host " | |_) | | | | '__/ _ \|  _| | '_ \ / _`` | | '_ \ / _ \ " -ForegroundColor DarkYellow
Write-Host " |  __/| |_| | | |  __/| |___| | | | (_| | | | | |  __/ " -ForegroundColor Yellow
Write-Host " |_|    \__, |_|  \___||_____|_| |_|\__, |_|_| |_|\___| " -ForegroundColor Yellow
Write-Host "        |___/                       |___/               " -ForegroundColor DarkYellow
Write-Host "  AMD RDNA 4 (ROCm) Local MoE + DFlash2 Turbo Runner" -ForegroundColor Cyan
Write-Host ""

if (!$isFullVram) {
    $argsList += @("--moe-cache-mib", "auto")
    Write-Host "  Mode    : Spilled MoE + VRAM Hot-Expert Cache ($modelGB GB file | Preset: $Preset)" -ForegroundColor Cyan
} else {
    $argsList += @("-ngl", "99")
    Write-Host "  Mode    : 100% Full-VRAM Offload ($modelGB GB shard 1 | Preset: $Preset)" -ForegroundColor Green
}

if ($UseMTP) {
    $argsList += @("--spec-type", "draft-mtp", "--spec-draft-n-max", "2", "--spec-draft-sampling", "probabilistic")
    Write-Host "  Draft   : Embedded Qwen4 MTP enabled (n_max=2, probabilistic)" -ForegroundColor Green
} elseif (!$NoDFlash -and (Test-Path $DraftModel)) {
    $argsList += @("--model-draft", $DraftModel, "--spec-type", "draft-dflash", "--spec-draft-n-max", "7", "--spec-draft-sampling", "probabilistic")
    Write-Host "  Draft   : DFlash2 enabled ($(Split-Path $DraftModel -Leaf), block=8, probabilistic)" -ForegroundColor Green
} else {
    Write-Host "  Draft   : Disabled" -ForegroundColor DarkGray
}

Write-Host "  Model   : $(Split-Path $Model -Leaf)" -ForegroundColor White
Write-Host "  Alias   : $modelAlias" -ForegroundColor White
if ($hasLora) {
    $loraMiB = [math]::Round((Get-Item $Lora).Length / 1MB, 0)
    Write-Host "  LoRA    : $(Split-Path $Lora -Leaf) ($loraMiB MiB)" -ForegroundColor Magenta
}
if ($hasVision) {
    $mmMiB = [math]::Round((Get-Item $Mmproj).Length / 1MB, 0)
    $mmLoc = if ($VisionGpu) { "GPU VRAM" } else { "CPU RAM (0 MiB VRAM)" }
    Write-Host "  Vision  : $(Split-Path $Mmproj -Leaf) ($mmMiB MiB on $mmLoc)" -ForegroundColor Cyan
}
Write-Host "  Config  : KV=$kvType | Ctx=$Ctx | uBatch=$Ubatch | WDDM Margin=${VramReserveMiB} MiB" -ForegroundColor White
if ($otherVramMiB -gt 1400) {
    Write-Host "  Notice  : Other apps using $([math]::Round($otherVramMiB)) MiB VRAM (top: $topConsumer) -> auto-adjusted WDDM margin." -ForegroundColor Yellow
}
if ($useApiKeyFile) {
    Write-Host "  Auth    : API key ENABLED (loaded from $keyFile)" -ForegroundColor Magenta
} elseif ($isNetworkExposed) {
    Write-Host "  Auth    : WARNING - API key disabled on network bind ($BindHost)!" -ForegroundColor Red
}
Write-Host "  Local   : http://127.0.0.1:$Port/v1   (Web UI: http://127.0.0.1:$Port)" -ForegroundColor Green
if ($isNetworkExposed) {
    $netIps = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceAlias -notmatch 'Loopback|vEthernet' -and $_.IPAddress -notmatch '^169\.254\.' }
    foreach ($nip in $netIps) {
        Write-Host ("  Network : http://{0}:{1}/v1   ({2})" -f $nip.IPAddress, $Port, $nip.InterfaceAlias) -ForegroundColor Cyan
    }
    $fwRule = Get-NetFirewallRule -Direction Inbound -Enabled True -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match "PyreEngine|llama-server|$Port" } | Select-Object -First 1
    if (!$fwRule) {
        Write-Host "  Firewall: No inbound TCP $Port rule detected -> run once in Admin PowerShell:" -ForegroundColor Yellow
        Write-Host "            New-NetFirewallRule -DisplayName 'PyreEngine TCP $Port' -Direction Inbound -Protocol TCP -LocalPort $Port -Profile Private -Action Allow" -ForegroundColor Yellow
    }
}
Write-Host "  Claude  : http://127.0.0.1:$Port      (Anthropic /v1/messages -> run .\pyre-claude.bat)" -ForegroundColor Green
Write-Host ""

& $ServerBin @argsList
