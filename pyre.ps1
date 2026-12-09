# PyreEngine — High-Speed AMD RDNA 4 (ROCm) Runner & Auto-Tuner for Qwen4-35B-A3B
# Benchmarked at 96.6 tok/s (Q4 KV) / 88.3 tok/s (Q8 KV) on RX 9060 XT 16 GB (full Q4_K_M @ 32K ctx)
# OpenAI-compatible API: http://127.0.0.1:8080/v1  |  Built-in Web UI: http://127.0.0.1:8080

param(
    [string]$Model = "",
    [string]$ServerBin = "",
    [string]$DraftModel = "",
    [int]$Port = 8080,
    [int]$Ctx = 32768,
    [int]$VramReserveMiB = 0,      # 0 = Auto-detect Windows WDDM VRAM used by desktop/browser/games + 768 MiB cushion (min 1280)
    [int]$Ubatch = 512,
    [switch]$QualityKV,            # Use q8_0 KV cache (88.3 tok/s) instead of q4_0 (96.6 tok/s)
    [switch]$NoDFlash              # Disable DFlash2 speculative decoding (~47 tok/s baseline)
)

$Root = $PSScriptRoot
$ModelsDir = Join-Path $Root "models"
$WebUiDir  = Join-Path $Root "webui"
New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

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

# 2. Locate DFlash2 drafter (auto-download 229 MB Q4_K_M drafter if absent)
if ([string]::IsNullOrWhiteSpace($DraftModel)) {
    $DraftModel = Join-Path $ModelsDir "dflash-Qwen4-35B-A3B-Q4_K_M.gguf"
}
if (!$NoDFlash -and !(Test-Path $DraftModel)) {
    Write-Host "DFlash2 drafter not found; downloading dflash-Qwen4-35B-A3B-Q4_K_M.gguf (229 MB)..." -ForegroundColor Yellow
    & curl.exe -L -C - --retry 3 -o $DraftModel "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/MTP/dflash-Qwen4-35B-A3B-Q4_K_M.gguf"
}

# 3. Auto-discover best Qwen4-35B-A3B GGUF (16GB-fit models first, then HF cache)
if ([string]::IsNullOrWhiteSpace($Model)) {
    $localPreferred = @(
        (Join-Path $ModelsDir "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ2_XS\Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf"),
        (Join-Path $ModelsDir "Abiray-Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S\Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S-00001-of-00002.gguf"),
        (Join-Path $ModelsDir "ISTA-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS\Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"),
        (Join-Path $ModelsDir "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ3_S\Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00001-of-00002.gguf")
    )
    foreach ($c in $localPreferred) {
        if (Test-Path $c) { $Model = $c; break }
    }
    if ([string]::IsNullOrWhiteSpace($Model)) {
        $hfHub = Join-Path $env:USERPROFILE ".cache\huggingface\hub"
        if (Test-Path $hfHub) {
            $found = Get-ChildItem -Path $hfHub -Recurse -Filter "*Qwen4-35B-A3B*.gguf" -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notmatch '00002-of-|mmproj|ngram|dflash|mtp-' } |
                Sort-Object Length -Descending |
                Select-Object -First 1
            if ($found) { $Model = $found.FullName }
        }
    }
}

if ([string]::IsNullOrWhiteSpace($Model) -or !(Test-Path $Model)) {
    Write-Host "ERROR: No Qwen4-35B-A3B GGUF model found." -ForegroundColor Red
    Write-Host "Run .\download_models.ps1 to download a 16GB-optimized Qwen4-35B-A3B model, or pass -Model <path>." -ForegroundColor Yellow
    exit 1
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
    # Cap reserve so we always leave room for the model even if counters spike
    if ($VramReserveMiB -gt 4096) { $VramReserveMiB = 4096 }
}

$kvType  = if ($QualityKV) { "q8_0" } else { "q4_0" }
$modelGB = [math]::Round((Get-Item $Model).Length / 1GB, 2)

$argsList = @(
    "-m", $Model,
    "--alias", "PyreEngine/Qwen4-35B-A3B",
    "--host", "127.0.0.1",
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

if (Test-Path (Join-Path $WebUiDir "index.html")) {
    $argsList += @("--path", $WebUiDir)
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

if ($modelGB -gt 15.0) {
    $argsList += @("--moe-cache-mib", "auto")
    Write-Host "  Mode    : Spilled MoE + VRAM Hot-Expert Cache ($modelGB GB file)" -ForegroundColor Cyan
} else {
    $argsList += @("-ngl", "99")
    Write-Host "  Mode    : 100% Full-VRAM Offload ($modelGB GB shard 1)" -ForegroundColor Green
}

if (!$NoDFlash -and (Test-Path $DraftModel)) {
    $argsList += @("--model-draft", $DraftModel, "--spec-type", "draft-dflash", "--spec-draft-n-max", "7", "--spec-draft-sampling", "probabilistic")
    Write-Host "  Draft   : DFlash2 enabled ($(Split-Path $DraftModel -Leaf), block=8, probabilistic)" -ForegroundColor Green
} else {
    Write-Host "  Draft   : Disabled" -ForegroundColor DarkGray
}

Write-Host "  Model   : $(Split-Path $Model -Leaf)" -ForegroundColor White
Write-Host "  Config  : KV=$kvType | Ctx=$Ctx | uBatch=$Ubatch | WDDM Margin=${VramReserveMiB} MiB" -ForegroundColor White
if ($otherVramMiB -gt 1400) {
    Write-Host "  Notice  : Other apps using $([math]::Round($otherVramMiB)) MiB VRAM (top: $topConsumer) -> auto-adjusted WDDM margin." -ForegroundColor Yellow
}
Write-Host "  API     : http://127.0.0.1:$Port/v1   (Web UI: http://127.0.0.1:$Port)" -ForegroundColor Green
Write-Host ""

& $ServerBin @argsList
