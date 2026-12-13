# PyreEngine

**High-speed local AMD RDNA 4 (ROCm) runner & tuning stack for Qwen4-35B-A3B — our own local "mini Opus 5.5" on consumer hardware.**

PyreEngine takes a consumer **AMD Radeon RX 9060 XT (16 GB, `gfx1200`)** running **`Qwen4-35B-A3B` (32K context)** on Windows from **19.6 tok/s** up to:
- **`142.8 tok/s`** (**7.29× speedup**, loads in **7.6 s**) on **`AtomicChat AD-IQ2_XS`** (100% Full-VRAM + lossless `f16` KV cache + DFlash2 `Q8_0`, using only `12.64 GiB / 16 GiB` VRAM!)
- **`96.6 tok/s`** (**4.93× speedup**) on full 4-bit **`Q4_K_M`** (`--moe-cache-mib auto` + DFlash2 `Q4_K_M`, zero quantization drop)

---

## Verified Benchmarks

Measured live on **Windows 10 x64**, **AMD Radeon RX 9060 XT 16 GB (`gfx1200`, 322 GB/s)**, **Ryzen 9 3900 (12-core)**, **40 GB DDR4-2400**, at **32,768 context**:

| Model & Setup | Load | Prompt (PP) | Decode (TG) | Speedup | Notes |
|---|---:|---:|---:|---:|---|
| `Q4_K_M` default `llama-server` (broken MTP → FA off, `mmap`) | 19.8 s | 112.3 tok/s | **19.6 tok/s** | 1.0× | 2.02 GB VRAM wasted; 19/40 MoE layers on slow RAM |
| `Q4_K_M` + ROCm + FA ON + Pinned RAM + `--moe-cache-mib auto` (`q8_0` KV) | 33.0 s | 157.7 tok/s | **47.3 tok/s** | 2.41× | Zero drafting; 12.7 GiB VRAM LRU expert cache |
| `Q4_K_M` + PyreEngine (`dflash-Q4_K_M`, WDDM auto-margin, `q8_0` KV) | 25.0 s | 98.7 tok/s | **88.3 tok/s** | 4.51× | Near-lossless `q8_0` KV cache |
| `Q4_K_M` + PyreEngine (`dflash-Q4_K_M`, WDDM auto-margin, `q4_0` KV) | 25.0 s | 105.6 tok/s | **96.6 tok/s** | 4.93× | 11.8 GiB VRAM MoE cache + 60% DFlash2 accept |
| `AD-IQ2_XS` 100% VRAM baseline (no drafting) | 5.6 s | 227.9 tok/s | **57.7 tok/s** | 2.94× | Zero CPU MoE spill; 11.4 GiB weights in VRAM |
| `AD-IQ2_XS` 100% VRAM + Embedded MTP (`-UseMTP`, `n=2`) | 6.5 s | 193.7 tok/s | **87.7 tok/s** | 4.47× | 78% code / 47% chat accept (`66.9 tok/s` chat) |
| **`AD-IQ2_XS` + PyreEngine Default (`-NoLora`, `f16` KV + `dflash-Q8_0`)** | **7.6 s** | **202.2 tok/s** | **142.8 tok/s** | **7.29×** | **100% VRAM (`12.64 GiB`), lossless `f16` KV, 65.3% DFlash accept** |
| **`Mythologia 5.2` Turbo (`32K`, `q8_0` LoRA, `q8_0` KV, `dflash-Q8_0`)** | **9.3 s** | **362.0 tok/s** | **61.7–103.2 tok/s** | **5.27×** | **256-expert MoE LoRA (`1.75 GiB`), 46% fresh / 96.3% edit accept** |
| **`Mythologia 5.2` Claude Code (`64K`, `q8_0` LoRA, `q4_0` KV, `dflash-Q8_0`)** | **8.4 s** | **245.3 tok/s** | **66.0–101.0 tok/s** | **5.15×** | **64K ctx + native Anthropic `/v1/messages` + tool calling** |

---

## Why PyreEngine Hits ~96+ tok/s on a 16 GB AMD Card

1. **Windows WDDM VRAM Cliff (`--fit-target 1280`):** On Windows, `hipMemGetInfo` does not subtract desktop/DWM VRAM usage. Pushing `llama-server` past ~15 GB caused Windows WDDM to silently page hot GPU buffers to DDR4-2400 RAM (dropping speed from `96.6` down to `33.8 tok/s`). Reserving **`1280 MiB`** keeps the entire `11.8 GiB` MoE hot-expert cache strictly inside physical GDDR6.
2. **Pinned Host RAM + Lazy PLE + Dynamic VRAM MoE Cache (`--load-mode none --lazy-mode on --moe-cache-mib auto`):** Keeps the 13+ GB n-gram/PLE lookup table streaming lazily from NVMe, pins spilled MoE experts in host RAM instead of evicting `mmap` pages, and caches the hottest routed experts dynamically in VRAM.
3. **DFlash2 Block-Diffusion Speculative Decoding (`--spec-type draft-dflash --spec-draft-n-max 7`):** Adds a tiny **229 MB** block-diffusion drafter (`block_size = 8`, ~60% acceptance on coding tasks), roughly **2×** decoding speed with bit-identical target verification.
4. **Flash Attention ON + Compact KV (`--flash-attn on -ctk q4_0 -ctv q4_0` / `q8_0`):** Prevents the `~2.02 GB` compute-buffer bloat seen when Flash Attention falls back to `off`, freeing space for thousands more cached MoE experts.

---

## Quick Start (Windows + AMD RDNA 4 / ROCm)

### Prerequisites
- **AMD Radeon RX 9060 XT / RX 9070 / RDNA 4** (or ROCm-supported Radeon GPU) with **AMD Adrenalin** driver (26.11.2+ WHQL recommended).
- **Unsloth's ROCm `llama-server.exe`** (bundled automatically when you install [Unsloth Studio](https://unsloth.ai), including `rocblas` & `hipblaslt` `gfx1200` kernels), or pass `-ServerBin <path>`.
- A `Qwen4-35B-A3B` GGUF model (or run `.\download_models.ps1`).

### 1. Run PyreEngine (OpenAI API + Anthropic Claude Code API + Web UI)
Double-click **`pyre.bat`** or run in PowerShell:

```powershell
# Default auto-tuned speed (auto-loads Mythologia 5.2 Q8_0 LoRA if present)
.\pyre.ps1

# Claude Code CLI preset (64K context, Q8_0 LoRA, Q4_0 KV, DFlash Q8_0 -> 66-101 tok/s)
.\pyre.ps1 -Preset claude

# Max-Quality preset (full 4-bit Q4_K_M + lossless F16 LoRA + Q8_0 KV + MoE Cache)
.\pyre.ps1 -Preset max-quality

# Pure base AD-IQ2_XS without LoRA (142.8 tok/s, lossless F16 KV)
.\pyre.ps1 -NoLora

# Launch Claude Code CLI directly against local Mythologia 5.2 (leaves ~/.claude/settings.json untouched!)
.\pyre-claude.bat
# Or with Max-Quality 4-bit base + F16 LoRA:
.\pyre-claude.ps1 -MaxQuality

# Vision (image/screenshot input via mmproj-Qwen4-35B-A3B-F16.gguf — auto-loads on CPU RAM, 0 MB VRAM cost!)
.\download_models.ps1 -Preset mmproj
.\pyre.ps1 -Vision             # Auto-downloads mmproj if missing; pass -VisionGpu for GPU offload or -NoVision to disable

# LAN + Tailscale network server with API key auth (binds 0.0.0.0:8080, auto-creates ~\.config\pyre\api.key)
.\pyre-lan.bat                 # Or: .\pyre.ps1 -Preset claude -Lan -Port 8080
```

### Converting Unsloth Qwen4-35B-A3B MoE LoRAs to GGUF (`tools/convert_qwen4_moe_lora.py`)
Upstream `llama.cpp/convert_lora_to_gguf.py` does not yet unpack Unsloth/PEFT `rank_major` fused 256-expert `ParamWrapper` tensors (`mlp.experts.gate_up_proj` + `mlp.experts.down_proj`) or merge `in_proj_qkv` + `in_proj_z` into `qwen4exp`'s `attn_qkv_gate` weight. Use [`tools/convert_qwen4_moe_lora.py`](tools/convert_qwen4_moe_lora.py):

```powershell
python .\tools\convert_qwen4_moe_lora.py `
  --lora-dir .\path\to\adapter `
  --llama-cpp-dir .\llama.cpp `
  --base-gguf .\models\AtomicChat-Qwen4-35B-A3B-Uncensored-AD-IQ2_XS\Qwen4-35B-A3B-Uncensored-AD-IQ2_XS-00001-of-00002.gguf `
  --outtype f16 `
  --outfile .\models\qwen4-neon-mythologia5.2-lora-f16.gguf
```

Pre-converted F16 GGUF LoRA weights: **[Lord-H4D3ZS/qwen4-neon-mythologia5.2-lora](https://huggingface.co/Lord-H4D3ZS/qwen4-neon-mythologia5.2-lora)** (`680` tensors: `220` 2D + `120` 3D MoE expert LoRA pairs).

Connect any agent/IDE (Cline, OpenCode, Aider, Continue, Atomic Chat custom OpenAI provider) to:
- **Base URL:** `http://127.0.0.1:8080/v1`
- **Model:** `PyreEngine/Qwen4-35B-A3B`

### 2. Optional: Push to 110–150+ tok/s (100% Full-VRAM Fit)
Run the resumable downloader to grab a quant whose Shard 1 fits **100% inside 16 GB VRAM** (zero CPU spill; Shard 2 PLE stays on SSD):

```powershell
.\download_models.ps1
```
- **`[1]` AtomicChat Uncensored `AD-IQ2_XS`** (`12.7 GB` Shard 1 + `11.5 GB` PLE) → 100% VRAM fit
- **`[2]` Heretic v2 `GSQ-RCO IQ2_S`** (`12.5 GB` Shard 1 + `20.3 GB` Q8 PLE) → 100% VRAM fit, Heretic v2 + GSQ-RCO
- **`[3]` Abiray Uncensored `GSQ-RCO IQ2_S`** (`13.8 GB` Shard 1 + `11.5 GB` PLE) → 100% VRAM fit + strong coding + embedded MTP
- **`[4]` ISTA-DASLab `GSQ-RCO IQ3_XXS`** (`15.5 GB` Shard 1 + `11.5 GB` PLE) → 99.1%–100.2% of BF16 coding quality

### 3. Optional: Native AMD HIP Alternative (`Strata`)
If you also want to try **Niko1221/Strata** (which ships a native Windows `rx9070` / `gfx1200` ROCm 10.2 HIP package):

```powershell
.\install_strata_amd.ps1
```

---

## Using PyreEngine Flags Inside Unsloth Studio

Set these per-model overrides for `Qwen4-35B-A3B` inside **Unsloth Studio**:
- **Context Length:** `32768`
- **KV Cache:** `q4_0` (speed, ~96 tok/s) or `q8_0` (quality, ~88 tok/s)
- **Speculative Decoding:** `dflash` (`spec_draft_n_max = 7`, draft model: `models\dflash-Qwen4-35B-A3B-Q4_K_M.gguf`)
- **Load Mode:** `none`
- **uBatch Size:** `512` | **Cache RAM:** `512`
- **Extra Arguments:**
  ```text
  --flash-attn on --lazy-mode on --moe-cache-mib auto --fit-target 1280
  ```

---

## Credits & Open-Source Community

PyreEngine stands entirely on the shoulders of the open-source local AI community — huge respect and credit to every team and contributor whose breakthroughs made running a local "mini Opus 5.5" at ~100 tok/s on a single consumer AMD GPU possible:

- **[ggml-org / llama.cpp](https://github.com/ggml-org/llama.cpp)** — The core C++/ROCm inference engine, Flash Attention, quantized KV caches, DFlash2 support, and dynamic MoE VRAM caching (`--moe-cache-mib`).
- **[Unsloth AI](https://github.com/unslothai/unsloth)** & **[unslothai/llama.cpp](https://github.com/unslothai/llama.cpp)** — `--moe-cache-mib auto`, Windows ROCm `gfx1200` prebuilt binaries with full `rocblas`/`hipblaslt` kernels, Unsloth Studio, and the [Qwen4-35B-A3B GGUF & DFlash2 drafter releases](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF).
- **[Alibaba Qwen Team](https://huggingface.co/Qwen)** — For open-weighting **`Qwen4-35B-A3B`** (3B-active sparse MoE + Gated DeltaNet hybrid attention + offloaded PLE n-gram table + native 1M context).
- **[RadixArk](https://huggingface.co/RadixArk)** — For the **`Qwen4-35B-A3B-Dflash2`** block-diffusion speculative drafter that nearly doubled our decode speed.
- **[Niko1221 / Strata](https://github.com/Niko1221/Strata)** — For pioneering AMD RDNA 4 (`gfx1200`) Windows HIP optimization and documenting the critical **Windows WDDM `1280 MiB` VRAM reserve** behavior on 16 GB cards.
- **[jesdga95 / Basalt](https://github.com/jesdga95/basalt)** — For inspiring the community around ultra-fast MoE expert streaming and local high-throughput inference.
- **[AtomicBot-ai / Atomic Chat](https://github.com/AtomicBot-ai/Atomic-Chat)** & **[AtomicChat](https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF)** — For open-sourcing Atomic Chat, TurboQuant, and split-PLE uncensored Qwen4-35B-A3B GGUFs (`AD-IQ2_XS` / `AD-IQ3_S`).
- **[ISTA-DASLab](https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF)** — For **GSQ-RCO** non-uniform per-tensor quantization preserving near-BF16 coding accuracy at 2.75–3.25 bpw.
- **[Heretic (`p-e-w/heretic`)](https://github.com/p-e-w/heretic)** — In tribute to **Philipp Emanuel Weidmann (`p-e-w`)**, founder of Heretic, whose open-source Pareto-optimized abliteration toolkit (and community maintainers carrying it forward, alongside **[OS-Software Heretic v2 GGUFs](https://huggingface.co/OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v2-GGUF)**) transformed open-weight research and security workflows.
- **[OBLITERATUS / elder-plinius](https://huggingface.co/OBLITERATUS/Qwen4-35B-A3B-OBLITERATED)** & **[Abiray](https://huggingface.co/Abiray/Qwen4-35B-A3B-GSQ-RCO-Uncensored-abliterated-GGUF)** — For Pliny's zero-LoRA obliterated `Qwen4-35B-A3B` base and community uncensored/abliterated builds.

---

## License

MIT — see [LICENSE](LICENSE). Upstream model weights and `llama.cpp` binaries remain subject to their respective licenses.
