# PyreEngine — Headless Ubuntu Server Dual-Boot Guide (MSI B450M + RX 9060 XT 16 GB)

Run your desktop as a dedicated, zero-display-overhead AMD ROCm inference rig for your laptop while keeping Windows 10 intact for gaming/daily apps.

---

## 1. Hardware Slot Plan (MSI B450M MORTAR TITANIUM / MS-7B89)

Do **not** swap your M.2 drives:

| Slot | Bus / Lanes | What to put here | Why |
| :--- | :--- | :--- | :--- |
| **`M2_1`** (top, CPU) | **PCIe 3.0 x4** (`~3.5 GB/s`) | **Keep your 1 TB Kingston NVMe** (Windows + GGUFs) | Direct CPU lanes = fastest model & PLE shard streaming |
| **`M2_2`** (bottom, B450) | **PCIe 2.0 x4** (`~1.6–2.0 GB/s`, **NVMe only**) | **Install your 256 GB Teclast NVMe** (Ubuntu Server) | Clean physical OS isolation; zero risk to Windows |

> **Check before installing:**
> 1. Confirm the 256 GB Teclast M.2 is **NVMe PCIe** (M-key), not M.2 SATA (`M2_2` on MS-7B89 does not support M.2 SATA).
> 2. Populating `M2_2` disables the bottom **`PCI_E4`** x16 slot (your RX 9060 XT in top `PCI_E1` is unaffected).
> 3. **256 GB is plenty:** Ubuntu Server + ROCm + `llama.cpp` uses `~15–20 GB`, leaving `~230 GB` free — enough for both OS and local copies of `AD-IQ2_XS` + `Mythologia 5.2` if you want them on ext4.

---

## 2. Before Rebooting (On Windows — 30 Seconds)

Disable Windows **Fast Startup** so Windows cleanly flushes NTFS (required if Ubuntu mounts your 1 TB Kingston read-only to share GGUFs):

```powershell
# Run in an elevated PowerShell:
powercfg /h off
```

---

## 3. Install Ubuntu Server on the 256 GB Teclast NVMe

1. Flash **Ubuntu Server 26.04 LTS** (or **Ubuntu Server 24.04.3+ LTS** — select HWE kernel `6.14+` for RX 9060 XT `gfx1200`).
2. During install:
   - Pick **ONLY the 256 GB Teclast NVMe** (leave the 1 TB Kingston untouched!).
   - Check **Install OpenSSH server**.
3. After first boot into Ubuntu Server:
   ```bash
   git clone https://github.com/H4D3ZS/PyreEngine.git ~/PyreEngine
   cd ~/PyreEngine
   chmod +x linux/setup_ubuntu_rocm.sh linux/pyre-server.sh
   ./linux/setup_ubuntu_rocm.sh
   ```

---

## 4. Mount Your Existing Windows Models Read-Only (No Re-Download)

```bash
lsblk -f   # Find the NTFS partition UUID on your 1 TB Kingston NVMe
sudo mkdir -p /mnt/win
# Test mount:
sudo mount -t ntfs3 -o ro,uid=$(id -u),gid=$(id -g) /dev/<your-ntfs-part> /mnt/win
ls /mnt/win/Users/HADES/Desktop/ai/models
```
`linux/pyre-server.sh` automatically searches `/mnt/win/Users/HADES/Desktop/ai/{models,mythologia52}`!

---

## 5. Run Headless + Connect From Your Laptop

Start manually (or enable `linux/pyre-engine.service` for auto-start on boot):

```bash
./linux/pyre-server.sh
```

Lock firewall to LAN / Tailscale (never expose port 8080 publicly):
```bash
sudo ufw allow OpenSSH
sudo ufw allow from 192.168.0.0/16 to any port 8080 proto tcp
# Optional Tailscale (remote access anywhere):
# curl -fsSL https://tailscale.com/install.sh | sh && sudo tailscale up
# sudo ufw allow in on tailscale0 to any port 8080 proto tcp
sudo ufw enable
```

On your **laptop** (macOS / Linux / Windows):
```bash
export ANTHROPIC_BASE_URL="http://<desktop-lan-or-tailscale-ip>:8080"
export ANTHROPIC_AUTH_TOKEN="<paste key from ~/.config/pyre/api.key>"
export ANTHROPIC_MODEL="PyreEngine/qwen4-neon-mythologia5.2"
export ANTHROPIC_DEFAULT_OPUS_MODEL="$ANTHROPIC_MODEL"
export ANTHROPIC_DEFAULT_SONNET_MODEL="$ANTHROPIC_MODEL"
export ANTHROPIC_DEFAULT_HAIKU_MODEL="$ANTHROPIC_MODEL"
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
claude
```

---

## 6. Switching Between Ubuntu Server & Windows Over SSH

From your laptop over SSH when you need Windows back:
```bash
grep -i windows /boot/grub/grub.cfg | head -n 1   # check exact Windows Boot Manager entry
sudo grub-reboot "Windows Boot Manager (on /dev/nvme0n1p1)"
sudo reboot
```
Next reboot boots straight into Windows; the reboot after that returns to Ubuntu Server automatically.
