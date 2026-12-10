#!/usr/bin/env bash
# PyreEngine — Headless Ubuntu Server ROCm (AMD RDNA 4 / gfx1200) Setup & Build Script
# Tested target: Ubuntu Server 24.04.3+ LTS (HWE kernel 6.14+) or 26.04 LTS + RX 9060 XT 16 GB
set -euo pipefail

GPU_ARCH="${PYRE_GPU_ARCH:-gfx1200}"
LLAMA_REPO="${PYRE_LLAMA_REPO:-https://github.com/ggml-org/llama.cpp.git}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LLAMA_DIR="${PYRE_LLAMA_DIR:-$HOME/llama.cpp}"

echo "=== PyreEngine Ubuntu Server ROCm Setup (Target: $GPU_ARCH) ==="
echo "Kernel : $(uname -r)"
echo "OS     : $(grep -E '^PRETTY_NAME=' /etc/os-release | cut -d= -f2- | tr -d '"')"
lspci | grep -iE 'vga|display|3d' || true
echo ""

# 1. Warn if kernel < 6.14 (RDNA 4 / gfx1200 needs modern amdgpu kernel driver)
KVER="$(uname -r | cut -d. -f1-2)"
KMAJ="${KVER%%.*}"
KMIN="${KVER#*.}"
if (( KMAJ < 6 || (KMAJ == 6 && KMIN < 14) )); then
  echo "WARNING: Kernel $KVER detected. AMD RX 9060 XT (gfx1200) requires kernel 6.14+ (Ubuntu 24.04 HWE or 26.04)."
  echo "Run: sudo apt update && sudo apt install -y linux-generic-hwe-24.04 && sudo reboot"
fi

# 2. Base build tools & GPU group membership
sudo apt-get update
sudo apt-get install -y \
  build-essential cmake ninja-build git curl ca-certificates pkg-config \
  libcurl4-openssl-dev pciutils nvme-cli htop tmux ufw

sudo usermod -aG render,video "$USER"

# 3. Check ROCm toolchain (supports both /opt/rocm AMD repo and native Ubuntu 26.04/26.10 /usr apt packages)
if [[ -x /opt/rocm/bin/hipcc ]]; then
  ROCM_PATH="${ROCM_PATH:-/opt/rocm}"
  export PATH="$ROCM_PATH/bin:$PATH"
elif command -v hipcc >/dev/null 2>&1; then
  ROCM_PATH="${ROCM_PATH:-/usr}"
else
  echo ""
  echo "ROCm (hipcc) not found yet. Install native Ubuntu ROCm packages:"
  echo "  sudo apt update && sudo apt install -y rocm-hip-sdk rocblas-dev hipblas-dev"
  echo "  (On Ubuntu 26.10, check 'apt search amdrocm-gfx1200' for RDNA 4 library packages too.)"
  echo "After installing ROCm and rebooting, re-run this script to build llama-server for $GPU_ARCH."
  exit 1
fi

echo "Found hipcc: $(command -v hipcc) (ROCM_PATH=$ROCM_PATH)"
hipcc --version | head -n 2

# 4. Clone / update llama.cpp and compile native ROCm llama-server for gfx1200
if [[ ! -d "$LLAMA_DIR/.git" ]]; then
  git clone --depth 1 "$LLAMA_REPO" "$LLAMA_DIR"
else
  git -C "$LLAMA_DIR" pull --ff-only
fi

HIPCXX="$(command -v hipcc)"
CMAKE_FLAGS=(
  -B "$LLAMA_DIR/build"
  -G Ninja
  -DGGML_HIP=ON
  -DAMDGPU_TARGETS="$GPU_ARCH"
  -DCMAKE_HIP_ARCHITECTURES="$GPU_ARCH"
  -DCMAKE_BUILD_TYPE=Release
  -DLLAMA_CURL=ON
  -DLLAMA_BUILD_TESTS=OFF
  -DLLAMA_BUILD_EXAMPLES=OFF
)

# Enable rocWMMA FlashAttention automatically if header is installed
if [[ -f "$ROCM_PATH/include/rocwmma/rocwmma.hpp" || -f /usr/include/rocwmma/rocwmma.hpp ]]; then
  echo "rocWMMA detected -> enabling GGML_HIP_ROCWMMA_FATTN=ON"
  CMAKE_FLAGS+=(-DGGML_HIP_ROCWMMA_FATTN=ON)
fi

HIPCXX="$HIPCXX" HIP_PATH="$ROCM_PATH" cmake -S "$LLAMA_DIR" "${CMAKE_FLAGS[@]}"
cmake --build "$LLAMA_DIR/build" --target llama-server -j "$(nproc)"

mkdir -p "$REPO_ROOT/bin"
ln -sf "$LLAMA_DIR/build/bin/llama-server" "$REPO_ROOT/bin/llama-server"
echo ""
echo "Built native $GPU_ARCH llama-server -> $REPO_ROOT/bin/llama-server"

# 5. Print optional Windows NTFS read-only mount instructions (shares existing GGUFs without copying)
cat <<'EOF'

=== Optional: Mount Windows 1 TB NVMe Read-Only (No Model Re-Download) ===
1. Find your Windows NTFS partition UUID:
     lsblk -f
2. Create mount point & mount read-only with native kernel ntfs3:
     sudo mkdir -p /mnt/win
     sudo mount -t ntfs3 -o ro,uid=$(id -u),gid=$(id -g) /dev/nvme0n1p3 /mnt/win
3. To auto-mount on boot, add to /etc/fstab (replace UUID):
     UUID=<YOUR-NTFS-UUID> /mnt/win ntfs3 ro,nofail,uid=1000,gid=1000 0 0

=== Optional: Enable Headless LAN/Tailscale Auto-Start ===
1. Copy and edit linux/pyre-engine.service (update User= and paths if needed):
     sudo cp linux/pyre-engine.service /etc/systemd/system/pyre-engine.service
     sudo systemctl daemon-reload
     sudo systemctl enable --now pyre-engine
2. Check status & get your auto-generated API key:
     sudo journalctl -u pyre-engine -n 40 --no-pager
     cat ~/.config/pyre/api.key
EOF
