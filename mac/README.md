# PyreEngine — MacBook Air M1 / macOS Remote Client Kit

Run your Windows (or Ubuntu) **AMD RX 9060 XT (`qwen4-neon-mythologia5.2` + Vision + DFlash2)** seamlessly from your **MacBook Air M1** over home LAN (`<1 ms`) with automatic **Tailscale** fallback when away from home.

---

## 1. One-Time Setup on Your Windows 10 PC
1. Double-click **[enable-lan-firewall.bat](../enable-lan-firewall.bat)** once (accept UAC prompt) to open Windows Firewall TCP `8080` on Private networks (LAN + Tailscale).
2. Double-click **[pyre-lan.bat](../pyre-lan.bat)** to run PyreEngine on `0.0.0.0:8080` with API key auth.
3. Copy your API key from `C:\Users\HADES\.config\pyre\api.key`.

---

## 2. One-Command Install on MacBook Air M1
Open **Terminal** on your MacBook Air M1 and run:

```bash
curl -fsSL https://raw.githubusercontent.com/H4D3ZS/PyreEngine/main/mac/setup-mac.sh -o /tmp/setup-mac.sh && bash /tmp/setup-mac.sh
```

It saves your server IPs (`192.168.1.241` LAN + `100.66.240.24` Tailscale) and API key (`~/.config/pyre/api.key`, `chmod 600`), then installs 4 commands into `~/.local/bin`:

| Command | What It Does |
|---|---|
| `pyre-claude` | Launches **Claude Code CLI** on your Mac wired to your RX 9060 XT (edits Mac files, runs Mac shell/CTF tools, Vision screenshots, leaves `~/.claude/settings.json` untouched). |
| `eval "$(pyre-env)"` | Exports `OPENAI_BASE_URL`, `OPENAI_API_KEY`, `OPENAI_MODEL`, `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_MODEL` for Python SDKs, `aider`, `opencode`, `codex`, or CTF scripts. |
| `pyre-chat "..."` | Fast terminal chat or pipe (`cat challenge.py \| pyre-chat "find the vuln"`). Set `PYRE_THINK=true` to print `<think>` trace. |
| `pyre-status` | Tests LAN → Tailscale failover, API key auth, and round-trip latency. |

---

## 3. Connecting Mac GUI Apps (Cursor / Cline / Continue / Open WebUI / T3 Code / Atomic Chat)
- **Provider:** OpenAI-Compatible (or Anthropic-Compatible without `/v1`)
- **Base URL:** `http://192.168.1.241:8080/v1` *(or `http://100.66.240.24:8080/v1` over Tailscale)*
- **API Key:** value from `~/.config/pyre/api.key`
- **Model ID:** `PyreEngine/qwen4-neon-mythologia5.2`
- **Browser WebUI (with Ctrl+V screenshot paste):** open `http://192.168.1.241:8080` → **Settings** → paste API Key once.
