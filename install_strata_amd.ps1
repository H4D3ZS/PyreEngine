# One-click installer for Niko1221/Strata (Windows AMD RDNA 4 / RX 9060 XT gfx1200 HIP engine)
# Note: AtomicBot-ai's `atomic-engine` is CUDA 13 + Apple Metal only; upstream Strata v0.2.29+
# ships the native Windows rx9070 HIP package (gfx1200 + ROCm 10.2 TheRock) for your RX 9060 XT.

Write-Host "Installing Niko1221/Strata (Windows AMD HIP)..." -ForegroundColor Cyan
Write-Host "IMPORTANT: Make sure AMD Adrenalin 26.11.2+ (latest late-2026 driver) is installed for ROCm 10.2." -ForegroundColor Yellow
irm -TimeoutSec 120 https://github.com/Niko1221/Strata/releases/latest/download/install.ps1 | iex
Write-Host "`nDone! Open a NEW PowerShell window and run: strata launch" -ForegroundColor Green
Write-Host "Recommended model inside Strata for RX 9060 XT 16GB: Qwen4-35B-A3B -> GSQ-RCO IQ2_S (13.4 GB) or IQ3_XXS (15.5 GB) or Compact (11.5 GB)" -ForegroundColor Cyan
