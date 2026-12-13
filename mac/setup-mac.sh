#!/usr/bin/env bash
# PyreEngine Mac Client Installer (macOS Apple Silicon / Intel)
# Connects your MacBook Air M1 / Mac Mini to your Windows/Linux RX 9060 XT PyreEngine server
# over Home LAN (192.168.1.241:8080) with automatic Tailscale fallback (100.66.240.24:8080).
#
# Installs into ~/.local/bin:
#   pyre-claude  -> Launch Claude Code CLI wired to remote PyreEngine (leaves ~/.claude/settings.json untouched)
#   pyre-env     -> Run `eval "$(pyre-env)"` to export OPENAI_* and ANTHROPIC_* env vars for any SDK/CLI/CTF script
#   pyre-chat    -> Fast terminal chat / stdin pipe (`cat vuln.py | pyre-chat "audit this"`)
#   pyre-status  -> Verify LAN/Tailscale connectivity, latency, and API key auth
set -euo pipefail

LAN_IP="192.168.1.241"
TS_IP="100.66.240.24"
PORT="8080"
MODEL="PyreEngine/qwen4-neon-mythologia5.2"
API_KEY=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --lan-ip) LAN_IP="$2"; shift 2 ;;
    --ts-ip|--tailscale-ip) TS_IP="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --model) MODEL="$2"; shift 2 ;;
    --key|--api-key) API_KEY="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

CFG_DIR="$HOME/.config/pyre"
BIN_DIR="$HOME/.local/bin"
mkdir -p "$CFG_DIR" "$BIN_DIR"
chmod 700 "$CFG_DIR"

echo ""
echo "=== PyreEngine Mac Client Setup ==="
read -rp "Windows/Server LAN IP [$LAN_IP]: " in_lan || true
LAN_IP="${in_lan:-$LAN_IP}"
read -rp "Tailscale IP (fallback away from home) [$TS_IP]: " in_ts || true
TS_IP="${in_ts:-$TS_IP}"
read -rp "Port [$PORT]: " in_port || true
PORT="${in_port:-$PORT}"

if [[ -z "$API_KEY" ]]; then
  if [[ -f "$CFG_DIR/api.key" ]]; then
    read -rsp "PyreEngine API Key (leave blank to keep existing key): " in_key || true
    echo ""
    if [[ -n "$in_key" ]]; then API_KEY="$in_key"; fi
  else
    read -rsp "PyreEngine API Key (from Windows C:\\Users\\HADES\\.config\\pyre\\api.key): " API_KEY || true
    echo ""
  fi
fi

if [[ -n "$API_KEY" ]]; then
  (umask 077 && printf "%s\n" "$API_KEY" > "$CFG_DIR/api.key")
fi

cat > "$CFG_DIR/config.env" <<EOF
PYRE_LAN_IP="$LAN_IP"
PYRE_TS_IP="$TS_IP"
PYRE_PORT="$PORT"
PYRE_MODEL="$MODEL"
EOF
chmod 600 "$CFG_DIR/config.env"

# 1. pyre-resolve: picks fastest reachable endpoint (PYRE_URL override -> LAN -> Tailscale)
cat > "$BIN_DIR/pyre-resolve" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$HOME/.config/pyre/config.env"
[[ -f "$CFG" ]] && source "$CFG"
PYRE_LAN_IP="${PYRE_LAN_IP:-192.168.1.241}"
PYRE_TS_IP="${PYRE_TS_IP:-100.66.240.24}"
PYRE_PORT="${PYRE_PORT:-8080}"

if [[ -n "${PYRE_URL:-}" ]]; then
  printf "%s\n" "${PYRE_URL%/}"
  exit 0
fi

for ip in "$PYRE_LAN_IP" "$PYRE_TS_IP"; do
  [[ -z "$ip" ]] && continue
  if curl -fsS --connect-timeout 1 --max-time 2 "http://${ip}:${PYRE_PORT}/health" >/dev/null 2>&1; then
    printf "http://%s:%s\n" "$ip" "$PYRE_PORT"
    exit 0
  fi
done

echo "ERROR: Cannot reach PyreEngine on http://${PYRE_LAN_IP}:${PYRE_PORT} or http://${PYRE_TS_IP}:${PYRE_PORT}." >&2
echo "Check that pyre-lan.bat is running on Windows and enable-lan-firewall.bat was run once as Admin." >&2
exit 1
EOF
chmod +x "$BIN_DIR/pyre-resolve"

# 2. pyre-status: health + auth + latency check
cat > "$BIN_DIR/pyre-status" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
KEY_FILE="$HOME/.config/pyre/api.key"
BASE="$(pyre-resolve)"
KEY=""
[[ -f "$KEY_FILE" ]] && KEY="$(tr -d '\r\n' < "$KEY_FILE")"

START_MS="$(python3 -c 'import time; print(int(time.time()*1000))')"
HDR=()
[[ -n "$KEY" ]] && HDR=(-H "Authorization: Bearer $KEY")
RESP="$(curl -sS -w "\n%{http_code}" "${HDR[@]}" --max-time 5 "${BASE}/v1/models")"
CODE="$(printf "%s" "$RESP" | tail -n 1)"
BODY="$(printf "%s" "$RESP" | sed '$d')"
END_MS="$(python3 -c 'import time; print(int(time.time()*1000))')"
LAT=$(( END_MS - START_MS ))

echo "Endpoint : $BASE (${LAT} ms)"
if [[ "$CODE" == "200" ]]; then
  MODEL_ID="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d["data"][0]["id"] if d.get("data") else "unknown")' <<< "$BODY")"
  echo "Auth     : OK (HTTP 200)"
  echo "Model    : $MODEL_ID"
  echo "OpenAI   : ${BASE}/v1"
  echo "Anthropic: ${BASE}"
  echo "WebUI    : ${BASE}"
else
  echo "Auth     : FAILED (HTTP $CODE)" >&2
  echo "Response : $BODY" >&2
  exit 1
fi
EOF
chmod +x "$BIN_DIR/pyre-status"

# 3. pyre-env: export OPENAI_* and ANTHROPIC_* into current shell via `eval "$(pyre-env)"`
cat > "$BIN_DIR/pyre-env" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$HOME/.config/pyre/config.env"
KEY_FILE="$HOME/.config/pyre/api.key"
[[ -f "$CFG" ]] && source "$CFG"
BASE="$(pyre-resolve)"
KEY="pyre"
[[ -f "$KEY_FILE" ]] && KEY="$(tr -d '\r\n' < "$KEY_FILE")"
MODEL="${PYRE_MODEL:-PyreEngine/qwen4-neon-mythologia5.2}"

cat <<OUT
export PYRE_BASE_URL="${BASE}"
export OPENAI_BASE_URL="${BASE}/v1"
export OPENAI_API_BASE="${BASE}/v1"
export OPENAI_API_KEY="${KEY}"
export OPENAI_MODEL="${MODEL}"
export ANTHROPIC_BASE_URL="${BASE}"
export ANTHROPIC_AUTH_TOKEN="${KEY}"
export ANTHROPIC_API_KEY=""
export ANTHROPIC_MODEL="${MODEL}"
export ANTHROPIC_DEFAULT_OPUS_MODEL="${MODEL}"
export ANTHROPIC_DEFAULT_SONNET_MODEL="${MODEL}"
export ANTHROPIC_DEFAULT_HAIKU_MODEL="${MODEL}"
export CLAUDE_CODE_SUBAGENT_MODEL="${MODEL}"
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1"
export CLAUDE_CODE_MAX_OUTPUT_TOKENS="16384"
OUT
EOF
chmod +x "$BIN_DIR/pyre-env"

# 4. pyre-claude: launch Claude Code CLI on Mac against remote PyreEngine
cat > "$BIN_DIR/pyre-claude" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
eval "$(pyre-env)"
echo ""
echo "  PyreEngine Remote -> Claude Code CLI ($ANTHROPIC_MODEL)"
echo "  Endpoint : $ANTHROPIC_BASE_URL  (Vision + DFlash2 + 64K ctx on RX 9060 XT)"
echo "  Note     : ~/.claude/settings.json is untouched; cloud 'claude' still works normally."
echo ""
exec claude "$@"
EOF
chmod +x "$BIN_DIR/pyre-claude"

# 5. pyre-chat: fast CLI chat & stdin pipe for CTF scripts/terminal work
cat > "$BIN_DIR/pyre-chat" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
eval "$(pyre-env)"
THINK="${PYRE_THINK:-false}"
PROMPT="$*"
if [[ ! -t 0 ]]; then
  STDIN_DATA="$(cat)"
  if [[ -n "$PROMPT" ]]; then
    PROMPT="${PROMPT}"$'\n\n'"${STDIN_DATA}"
  else
    PROMPT="$STDIN_DATA"
  fi
fi
if [[ -z "$PROMPT" ]]; then
  echo "Usage: pyre-chat \"your prompt\"  OR  cat file.py | pyre-chat \"find bugs\"" >&2
  exit 1
fi
python3 - "$OPENAI_BASE_URL" "$OPENAI_API_KEY" "$OPENAI_MODEL" "$THINK" "$PROMPT" <<'PY'
import json, sys, urllib.request
base, key, model, think, prompt = sys.argv[1:6]
payload = {
    "model": model,
    "temperature": 0.25,
    "max_tokens": 4096,
    "chat_template_kwargs": {"enable_thinking": think.lower() == "true"},
    "messages": [{"role": "user", "content": prompt}],
}
req = urllib.request.Request(
    f"{base}/chat/completions",
    data=json.dumps(payload).encode("utf-8"),
    headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"},
)
with urllib.request.urlopen(req, timeout=300) as r:
    d = json.loads(r.read().decode("utf-8"))
msg = d["choices"][0]["message"]
if msg.get("reasoning_content") and think.lower() == "true":
    print(f"<think>\n{msg['reasoning_content']}\n</think>\n", file=sys.stderr)
print(msg.get("content", ""))
PY
EOF
chmod +x "$BIN_DIR/pyre-chat"

# Ensure ~/.local/bin is in ~/.zshrc
ZSHRC="$HOME/.zshrc"
touch "$ZSHRC"
if ! grep -q '\.local/bin' "$ZSHRC" 2>/dev/null; then
  printf '\n# PyreEngine remote CLI helpers\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$ZSHRC"
  echo "Added ~/.local/bin to $ZSHRC"
fi
export PATH="$BIN_DIR:$PATH"

echo ""
echo "=== Testing Connection to PyreEngine ==="
if pyre-status; then
  echo ""
  echo "SUCCESS! Open a new terminal (or run: source ~/.zshrc) and use:"
  echo "  pyre-claude                 # Full Claude Code agent powered by your RX 9060 XT"
  echo "  pyre-chat \"your question\"   # Instant terminal / stdin pipe helper"
  echo "  eval \"\$(pyre-env)\"          # Export OPENAI_* + ANTHROPIC_* for Python/Aider/OpenCode/CTF scripts"
  echo "  pyre-status                 # Check active LAN/Tailscale route & latency"
else
  echo ""
  echo "Setup files installed, but live check failed. Make sure:"
  echo "  1. On Windows: run enable-lan-firewall.bat once (Admin) to allow TCP $PORT."
  echo "  2. On Windows: pyre-lan.bat is running."
  echo "  3. Then re-run: pyre-status"
fi
