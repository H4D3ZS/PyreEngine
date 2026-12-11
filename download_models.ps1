# PyreEngine Model & Drafter Downloader (resumable via curl -C -)
# Downloads 16 GB VRAM-optimized Qwen4-35B-A3B GGUFs + DFlash2 drafter into .\models\

param(
    [ValidateSet("dflash", "atomic-iq2xs", "heretic-v2-gsq-iq2s", "atomic-iq3s", "abiray-gsq-iq2s", "ista-gsq-iq3xxs", "mythologia52-lora", "mythologia52-lora-q8", "mmproj", "menu")]
    [string]$Preset = "menu"
)

$ModelRoot = Join-Path $PSScriptRoot "models"
New-Item -ItemType Directory -Force -Path $ModelRoot | Out-Null

if ($Preset -eq "menu") {
    Write-Host ""
    Write-Host "=== PyreEngine Model Downloader (16 GB AMD RX 9060 XT / RDNA 4) ===" -ForegroundColor Cyan
    Write-Host "  [0] DFlash2 Drafter Only (Q8_0, 411 MB + Q4_K_M, 229 MB)      -> Pair with any Qwen4-35B-A3B GGUF"
    Write-Host "  [1] AtomicChat Uncensored AD-IQ2_XS   (12.7 GB + 11.5 GB PLE) -> 100% VRAM fit, ~130-143 tok/s"
    Write-Host "  [2] Heretic v2 GSQ-RCO IQ2_S (p-e-w)  (12.5 GB + 20.3 GB PLE) -> 100% VRAM fit, Heretic v2 + Q8 PLE"
    Write-Host "  [3] Abiray Uncensored GSQ-RCO IQ2_S   (13.8 GB + 11.5 GB PLE) -> 100% VRAM fit, better code + MTP"
    Write-Host "  [4] ISTA-DASLab GSQ-RCO IQ3_XXS       (15.5 GB + 11.5 GB PLE) -> 99.1-100% BF16 code quality"
    Write-Host "  [5] AtomicChat Uncensored AD-IQ3_S    (19.6 GB + 11.5 GB PLE) -> Near-Q4 quality + VRAM MoE cache"
    Write-Host "  [6] Mythologia 5.2 Qwen4 MoE LoRA Q8_0 (1.75 GB, 16GB best)   -> Zero WDDM spill on RX 9060 XT (66-103 tok/s)"
    Write-Host "  [7] Mythologia 5.2 Qwen4 MoE LoRA F16  (2.45 GB, lossless)    -> Full F16 precision (best on Linux / Q4_K_M)"
    Write-Host "  [8] Qwen4-35B-A3B Vision Projector     (858 MB, mmproj F16)   -> Enables image/screenshot vision (0 MB VRAM on CPU)"
    Write-Host ""
    $choice = Read-Host "Choose 0-8"
    switch ($choice) {
        "0" { $Preset = "dflash" }
        "1" { $Preset = "atomic-iq2xs" }
        "2" { $Preset = "heretic-v2-gsq-iq2s" }
        "3" { $Preset = "abiray-gsq-iq2s" }
        "4" { $Preset = "ista-gsq-iq3xxs" }
        "5" { $Preset = "atomic-iq3s" }
        "6" { $Preset = "mythologia52-lora-q8" }
        "7" { $Preset = "mythologia52-lora" }
        "8" { $Preset = "mmproj" }
        default { Write-Host "Cancelled."; exit 0 }
    }
}

$Jobs = switch ($Preset) {
    "dflash" {
        @{
            Dir = $ModelRoot
            Files = @(
                @{ Url = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf"; Name = "dflash-Qwen4-35B-A3B-Q8_0.gguf" },
                @{ Url = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/MTP/dflash-Qwen4-35B-A3B-Q4_K_M.gguf"; Name = "dflash-Qwen4-35B-A3B-Q4_K_M.gguf" }
            )
        }
    }
    "heretic-v2-gsq-iq2s" {
        @{
            Dir = Join-Path $ModelRoot "Heretic-v2-Qwen4-35B-A3B-GSQ-RCO-IQ2_S"
            Files = @(
                @{ Url = "https://huggingface.co/OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v2-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-Heretic-v2-GSQ-RCO-IQ2_S-00001-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-Heretic-v2-GSQ-RCO-IQ2_S-00001-of-00002.gguf" },
                @{ Url = "https://huggingface.co/OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v2-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-Heretic-v2-GSQ-RCO-IQ2_S-00002-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-Heretic-v2-GSQ-RCO-IQ2_S-00002-of-00002.gguf" }
            )
        }
    }
    "atomic-iq2xs" {
        @{
            Dir = Join-Path $ModelRoot "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ2_XS"
            Files = @(
                @{ Url = "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf" },
                @{ Url = "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00002-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00002-of-00002.gguf" }
            )
        }
    }
    "atomic-iq3s" {
        @{
            Dir = Join-Path $ModelRoot "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ3_S"
            Files = @(
                @{ Url = "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00001-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00001-of-00002.gguf" },
                @{ Url = "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00002-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-AD-IQ3_S-00002-of-00002.gguf" }
            )
        }
    }
    "abiray-gsq-iq2s" {
        @{
            Dir = Join-Path $ModelRoot "Abiray-Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S"
            Files = @(
                @{ Url = "https://huggingface.co/Abiray/Qwen4-35B-A3B-GSQ-RCO-Uncensored-abliterated-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S-00001-of-00002.gguf"; Name = "Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S-00001-of-00002.gguf" },
                @{ Url = "https://huggingface.co/Abiray/Qwen4-35B-A3B-GSQ-RCO-Uncensored-abliterated-GGUF/resolve/main/ngram/Qwen4-35B-A3B-ngram-IQ4_NL.gguf"; Name = "Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S-00002-of-00002.gguf" }
            )
        }
    }
    "ista-gsq-iq3xxs" {
        @{
            Dir = Join-Path $ModelRoot "ISTA-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS"
            Files = @(
                @{ Url = "https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/main/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"; Name = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf" },
                @{ Url = "https://huggingface.co/Abiray/Qwen4-35B-A3B-GSQ-RCO-Uncensored-abliterated-GGUF/resolve/main/ngram/Qwen4-35B-A3B-ngram-IQ4_NL.gguf"; Name = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf" }
            )
        }
    }
    "mythologia52-lora" {
        @{
            Dir = $ModelRoot
            Files = @(
                @{ Url = "https://huggingface.co/Lord-H4D3ZS/qwen4-neon-mythologia5.2-lora/resolve/main/qwen4-neon-mythologia5.2-lora-f16.gguf"; Name = "qwen4-neon-mythologia5.2-lora-f16.gguf" }
            )
        }
    }
    "mythologia52-lora-q8" {
        @{
            Dir = $ModelRoot
            Files = @(
                @{ Url = "https://huggingface.co/Lord-H4D3ZS/qwen4-neon-mythologia5.2-lora/resolve/main/qwen4-neon-mythologia5.2-lora-q8_0.gguf"; Name = "qwen4-neon-mythologia5.2-lora-q8_0.gguf" }
            )
        }
    }
    "mmproj" {
        @{
            Dir = $ModelRoot
            Files = @(
                @{ Url = "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/mmproj-Qwen4-35B-A3B-F16.gguf"; Name = "mmproj-Qwen4-35B-A3B-F16.gguf" }
            )
        }
    }
}

New-Item -ItemType Directory -Force -Path $Jobs.Dir | Out-Null

foreach ($item in $Jobs.Files) {
    $dest = Join-Path $Jobs.Dir $item.Name
    Write-Host "`nDownloading $($item.Name) -> $dest (resumable)..." -ForegroundColor Green
    & curl.exe -L -C - --retry 5 --retry-delay 3 -o $dest $item.Url
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Download failed for $($item.Name) (exit $LASTEXITCODE). Re-run script to resume." -ForegroundColor Red
        exit $LASTEXITCODE
    }
}

Write-Host "`nDownload complete: $($Jobs.Dir)" -ForegroundColor Cyan
Write-Host "Start PyreEngine with: .\pyre.bat" -ForegroundColor Green
