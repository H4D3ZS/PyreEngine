#!/usr/bin/env bash
# PyreEngine Linux Model Downloader (resumable curl -C -)
# Downloads the full 16 GB RX 9060 XT stack (AD-IQ2_XS + DFlash2 + Mythologia 5.2 LoRA F16/Q8_0 + Vision mmproj)
# Usage:
#   ./linux/download_models.sh              # Full Mythologia 5.2 headless Linux bundle (AD-IQ2_XS + DFlash2 Q8_0 + F16 LoRA + Vision mmproj)
#   ./linux/download_models.sh --q8-lora    # Use Q8_0 LoRA instead (for 96K+ context)
#   ./linux/download_models.sh --no-vision  # Skip 858 MB mmproj vision projector
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MODELS="$ROOT/models"
AD_DIR="$MODELS/AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ2_XS"
mkdir -p "$AD_DIR"

LORA_FILE="qwen4-neon-mythologia5.2-lora-f16.gguf"
WITH_VISION=1
for arg in "$@"; do
  case "$arg" in
    --q8-lora) LORA_FILE="qwen4-neon-mythologia5.2-lora-q8_0.gguf" ;;
    --no-vision) WITH_VISION=0 ;;
  esac
done

dl() {
  local url="$1" dest="$2"
  echo "Downloading $(basename "$dest") -> $dest"
  curl -L -C - --retry 5 --retry-delay 3 -o "$dest" "$url"
}

dl "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf" "$MODELS/dflash-Qwen4-35B-A3B-Q8_0.gguf"
dl "https://huggingface.co/Lord-H4D3ZS/qwen4-neon-mythologia5.2-lora/resolve/main/$LORA_FILE" "$MODELS/$LORA_FILE"
dl "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf" "$AD_DIR/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf"
dl "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00002-of-00002.gguf" "$AD_DIR/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00002-of-00002.gguf"
if (( WITH_VISION == 1 )); then
  dl "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/mmproj-Qwen4-35B-A3B-F16.gguf" "$MODELS/mmproj-Qwen4-35B-A3B-F16.gguf"
fi

echo ""
echo "ALL DOWNLOADS COMPLETE. Start server with: ./linux/pyre-server.sh"
