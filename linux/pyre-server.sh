#!/usr/bin/env bash
# PyreEngine — Headless Ubuntu Server ROCm Runner (AMD RDNA 4 / 16 GB VRAM, zero WDDM tax!)
# Reclaims ~2.2 GiB VRAM vs Windows: fits AD-IQ2_XS + lossless F16 Mythologia 5.2 LoRA + DFlash2 Q8_0 + 64K-96K ctx!
# Serves OpenAI (/v1/chat/completions), Anthropic (/v1/messages for Claude Code CLI), and Web UI on LAN/Tailscale.
#
# Usage:
#   ./linux/pyre-server.sh                         # Default: 64K ctx, F16/Q8_0 Mythologia 5.2 LoRA, LAN/Tailscale + API key
#   ./linux/pyre-server.sh --ctx 98304 --lora-q8   # 96K Claude Code context with Q8_0 LoRA
#   ./linux/pyre-server.sh --max-quality           # Full 4-bit Q4_K_M + F16 LoRA + MoE Cache
#   ./linux/pyre-server.sh --no-lora               # Base AD-IQ2_XS (lossless F16 KV, maximum tok/s)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PRESET="${PYRE_PRESET:-claude}"
HOST="${PYRE_HOST:-0.0.0.0}"
PORT="${PYRE_PORT:-8080}"
CTX="${PYRE_CTX:-65536}"
UBATCH="${PYRE_UBATCH:-1024}"
MODEL="${PYRE_MODEL:-}"
LORA="${PYRE_LORA:-}"
DRAFT="${PYRE_DRAFT:-}"
MMPROJ="${PYRE_MMPROJ:-}"
SERVER_BIN="${PYRE_SERVER_BIN:-}"
NO_LORA=0
PREFER_Q8_LORA=0
NO_DFLASH=0
USE_MTP=0
QUALITY_KV=0
VISION_GPU=0
NO_VISION=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --preset) PRESET="$2"; shift 2 ;;
    --host) HOST="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --ctx) CTX="$2"; shift 2 ;;
    --ubatch) UBATCH="$2"; shift 2 ;;
    --model) MODEL="$2"; shift 2 ;;
    --lora) LORA="$2"; shift 2 ;;
    --draft) DRAFT="$2"; shift 2 ;;
    --mmproj) MMPROJ="$2"; shift 2 ;;
    --lora-q8) PREFER_Q8_LORA=1; shift ;;
    --no-lora) NO_LORA=1; shift ;;
    --no-dflash) NO_DFLASH=1; shift ;;
    --use-mtp) USE_MTP=1; shift ;;
    --quality-kv) QUALITY_KV=1; shift ;;
    --max-quality) PRESET="max-quality"; QUALITY_KV=1; shift ;;
    --vision) NO_VISION=0; shift ;;
    --vision-gpu) VISION_GPU=1; NO_VISION=0; shift ;;
    --no-vision) NO_VISION=1; shift ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

# Search roots: local repo + optional read-only Windows NTFS mount (/mnt/win)
WIN_AI="/mnt/win/Users/HADES/Desktop/ai"
WIN_HF="/mnt/win/Users/HADES/.cache/huggingface/hub"

# 1. Locate ROCm llama-server binary
if [[ -z "$SERVER_BIN" ]]; then
  for c in "$ROOT/bin/llama-server" "$HOME/llama.cpp/build/bin/llama-server" "$(command -v llama-server 2>/dev/null || true)"; do
    if [[ -n "$c" && -x "$c" ]]; then SERVER_BIN="$c"; break; fi
  done
fi
if [[ -z "$SERVER_BIN" || ! -x "$SERVER_BIN" ]]; then
  echo "ERROR: llama-server binary not found. Run ./linux/setup_ubuntu_rocm.sh first." >&2
  exit 1
fi

# 2. Auto-discover Qwen4-35B-A3B model (checks local repo first, then /mnt/win)
if [[ -z "$MODEL" ]]; then
  if [[ "$PRESET" == "max-quality" ]]; then
    for hub in "$HOME/.cache/huggingface/hub" "$WIN_HF"; do
      if [[ -d "$hub" ]]; then
        found="$(find "$hub" -type f -name '*Qwen4-35B-A3B*Q4_K_M*.gguf' ! -name '*00002-of-*' ! -name '*dflash*' 2>/dev/null | head -n 1 || true)"
        if [[ -n "$found" ]]; then MODEL="$found"; break; fi
      fi
    done
  fi
  if [[ -z "$MODEL" ]]; then
    for base in "$ROOT/models" "$WIN_AI/models"; do
      for rel in \
        "AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ2_XS/Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf" \
        "Heretic-v2-Qwen4-35B-A3B-GSQ-RCO-IQ2_S/Qwen4-35B-A3B-Uncensored-Heretic-v2-GSQ-RCO-IQ2_S-00001-of-00002.gguf" \
        "Abiray-Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S/Qwen4-35B-A3B-Uncensored-GSQ-RCO-IQ2_S-00001-of-00002.gguf" \
        "ISTA-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"; do
        if [[ -f "$base/$rel" ]]; then MODEL="$base/$rel"; break 2; fi
      done
    done
  fi
fi
if [[ -z "$MODEL" || ! -f "$MODEL" ]]; then
  echo "ERROR: Qwen4-35B-A3B GGUF not found in $ROOT/models or $WIN_AI/models." >&2
  echo "Mount your Windows drive at /mnt/win or pass --model /path/to/model.gguf." >&2
  exit 1
fi

MODEL_BYTES="$(stat -c%s "$MODEL")"
IS_FULL_VRAM=0
if (( MODEL_BYTES <= 16106127360 )); then IS_FULL_VRAM=1; fi

# 3. Auto-discover Mythologia 5.2 LoRA
#    Headless Linux has ~15.85 GiB free VRAM -> F16 LoRA (2.45 GiB) fits cleanly at <=64K ctx!
if (( NO_LORA == 0 )) && [[ -z "$LORA" ]]; then
  if (( PREFER_Q8_LORA == 1 || CTX > 65536 )); then
    LORA_NAMES=("qwen4-neon-mythologia5.2-lora-q8_0.gguf" "qwen4-neon-mythologia5.2-lora-f16.gguf")
  else
    LORA_NAMES=("qwen4-neon-mythologia5.2-lora-f16.gguf" "qwen4-neon-mythologia5.2-lora-q8_0.gguf")
  fi
  for lname in "${LORA_NAMES[@]}"; do
    for dir in "$ROOT/mythologia52" "$ROOT/models" "$WIN_AI/mythologia52" "$WIN_AI/models"; do
      if [[ -f "$dir/$lname" ]]; then LORA="$dir/$lname"; break 2; fi
    done
  done
fi

MODEL_ALIAS="PyreEngine/Qwen4-35B-A3B"
if [[ -n "$LORA" && "$LORA" == *mythologia* ]]; then
  MODEL_ALIAS="PyreEngine/qwen4-neon-mythologia5.2"
fi

# 4. Auto-discover DFlash2 drafter
if (( NO_DFLASH == 0 && USE_MTP == 0 )) && [[ -z "$DRAFT" ]]; then
  if (( IS_FULL_VRAM == 1 )); then
    DRAFT_NAMES=("dflash-Qwen4-35B-A3B-Q8_0.gguf" "dflash-Qwen4-35B-A3B-Q4_K_M.gguf")
  else
    DRAFT_NAMES=("dflash-Qwen4-35B-A3B-Q4_K_M.gguf" "dflash-Qwen4-35B-A3B-Q8_0.gguf")
  fi
  for dname in "${DRAFT_NAMES[@]}"; do
    for dir in "$ROOT/models" "$WIN_AI/models"; do
      if [[ -f "$dir/$dname" ]]; then DRAFT="$dir/$dname"; break 2; fi
    done
  done
fi

# 4b. Auto-discover Qwen4-35B-A3B Vision projector (mmproj); CPU RAM default saves 860 MiB VRAM for F16 LoRA + KV
if (( NO_VISION == 0 )) && [[ -z "$MMPROJ" ]]; then
  for mname in "mmproj-Qwen4-35B-A3B-F16.gguf" "mmproj-Qwen4-35B-A3B-BF16.gguf" "mmproj-F16.gguf" "mmproj-BF16.gguf"; do
    for dir in "$ROOT/models" "$WIN_AI/models"; do
      if [[ -f "$dir/$mname" ]]; then MMPROJ="$dir/$mname"; break 2; fi
    done
  done
fi

# 5. API Key (required when listening on 0.0.0.0 for LAN/Tailscale security)
API_KEY="${PYRE_API_KEY:-}"
if [[ -z "$API_KEY" && "$HOST" != "127.0.0.1" && "$HOST" != "localhost" ]]; then
  KEY_DIR="$HOME/.config/pyre"
  KEY_FILE="$KEY_DIR/api.key"
  mkdir -p "$KEY_DIR"
  if [[ ! -f "$KEY_FILE" ]]; then
    (umask 077 && printf "pyre-%s\n" "$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')" > "$KEY_FILE")
    echo "Generated new API key -> $KEY_FILE"
  fi
  API_KEY="$(tr -d '\r\n' < "$KEY_FILE")"
fi

# 6. KV Cache selection (headless Linux has ~2.2 GiB more VRAM than Windows!)
if (( QUALITY_KV == 1 )); then
  KV_TYPE="q8_0"
elif (( IS_FULL_VRAM == 1 )) && [[ -z "$LORA" ]] && (( CTX <= 98304 )); then
  KV_TYPE="f16"
elif (( IS_FULL_VRAM == 1 )) && (( CTX <= 65536 )); then
  KV_TYPE="q8_0"
else
  KV_TYPE="q4_0"
fi

if (( IS_FULL_VRAM == 0 )) && [[ -z "${PYRE_UBATCH:-}" ]]; then
  UBATCH=512
fi

unset LLAMA_ARG_SPEC_TYPE || true

ARGS=(
  -m "$MODEL"
  --alias "$MODEL_ALIAS"
  --host "$HOST"
  --port "$PORT"
  --parallel 1
  -c "$CTX"
  --flash-attn on
  -ctk "$KV_TYPE"
  -ctv "$KV_TYPE"
  --load-mode auto
  --lazy-mode on
  --fit on
  --fit-ctx "$CTX"
  --fit-target 256
  --cache-ram 512
  --ubatch-size "$UBATCH"
  --jinja
)

if [[ -n "$API_KEY" ]]; then
  ARGS+=(--api-key "$API_KEY")
fi
if [[ -f "$ROOT/webui/index.html" ]]; then
  ARGS+=(--path "$ROOT/webui")
fi
if [[ -f "$ROOT/templates/qwen4-claude-safe.jinja" ]]; then
  ARGS+=(--chat-template-file "$ROOT/templates/qwen4-claude-safe.jinja")
fi
if [[ -n "$LORA" ]]; then
  ARGS+=(--lora "$LORA")
fi
if (( NO_VISION == 0 )) && [[ -n "$MMPROJ" ]]; then
  ARGS+=(--mmproj "$MMPROJ")
  if (( VISION_GPU == 0 )); then
    ARGS+=(--no-mmproj-offload)
  fi
fi
if (( IS_FULL_VRAM == 1 )); then
  ARGS+=(-ngl 99)
else
  # Upstream ggml-org/llama.cpp requires integer MiB for --moe-cache-mib; Unsloth fork accepts 'auto'
  if "$SERVER_BIN" --help 2>&1 | grep -qE -- '--moe-cache-mib.*auto'; then
    ARGS+=(--moe-cache-mib auto)
  else
    ARGS+=(--moe-cache-mib "${PYRE_MOE_CACHE_MIB:-11500}")
  fi
fi

if (( USE_MTP == 1 )); then
  ARGS+=(--spec-type draft-mtp --spec-draft-n-max 2 --spec-draft-sampling probabilistic)
elif (( NO_DFLASH == 0 )) && [[ -n "$DRAFT" ]]; then
  ARGS+=(--model-draft "$DRAFT" --spec-type draft-dflash --spec-draft-n-max 7 --spec-draft-sampling probabilistic)
fi

LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
echo ""
echo "=== PyreEngine Headless Linux ROCm Server ==="
echo "  Binary : $SERVER_BIN"
echo "  Model  : $(basename "$MODEL")"
echo "  Alias  : $MODEL_ALIAS"
echo "  LoRA   : ${LORA:-none}"
echo "  Draft  : ${DRAFT:-none}"
if (( NO_VISION == 0 )) && [[ -n "$MMPROJ" ]]; then
  echo "  Vision : $(basename "$MMPROJ") ($( (( VISION_GPU == 1 )) && echo 'GPU VRAM' || echo 'CPU RAM, 0 MiB VRAM' ))"
else
  echo "  Vision : disabled"
fi
echo "  Config : KV=$KV_TYPE | Ctx=$CTX | uBatch=$UBATCH | Headless VRAM reserve=256 MiB"
echo "  Bind   : http://$HOST:$PORT (LAN: http://${LAN_IP:-<server-ip>}:$PORT)"
if [[ -n "$API_KEY" ]]; then
  echo "  Auth   : API key enabled (saved in ~/.config/pyre/api.key)"
fi
echo ""
echo "  Laptop Claude Code CLI:"
echo "    export ANTHROPIC_BASE_URL=\"http://${LAN_IP:-<server-ip>}:$PORT\""
echo "    export ANTHROPIC_AUTH_TOKEN=\"\$(cat ~/.config/pyre/api.key)\""
echo "    export ANTHROPIC_MODEL=\"$MODEL_ALIAS\""
echo "    claude"
echo ""

exec "$SERVER_BIN" "${ARGS[@]}"
