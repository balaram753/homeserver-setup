# 1. OS Installation — Raspberry Pi 5 (headless)

Do this **before** running `setup-server.sh`. Goal: Pi boots, is on Wi-Fi/Ethernet,
and accepts SSH. No monitor needed.

---

## What you need
- Raspberry Pi 5 (4 GB / 8 GB / 16 GB), power supply, microSD card (32 GB+)
- SunFounder Pironman 5 case (if used) — installed before boot
- Another computer with an SD card slot / USB adapter
- Your Wi-Fi SSID and password

---

## Step 1 — Flash with Raspberry Pi Imager

1. Install **Raspberry Pi Imager** on your laptop and open it.
2. Choose **Device → Raspberry Pi 5**.
3. Choose **OS → Raspberry Pi OS (64-bit)** — Lite is fine for a headless server.
4. Choose your microSD card.
5. Click the **gear icon (⚙️) / Edit settings** and set:

| Setting | Value |
|---|---|
| Set hostname | `<HOSTNAME>` (e.g. `xoker`) |
| Enable SSH | ✅ **Yes** — password authentication |
| Set username and password | `<TARGET_USER>` / `<USER_PASSWORD>` |
| Configure wireless LAN | SSID `<WIFI_SSID>`, password `<WIFI_PASS>`, country `IN` |
| Set locale / timezone | `Asia/Kolkata` |
| Under **Services** | ✅ Enable I2C and SPI (needed for Pironman OLED) |

6. Save, then **Write**. Wait for verification to finish.
7. Eject the SD card, insert into the Pi.

> If using an existing SD card with data you must preserve, stop and take a
> baseline snapshot first. This guide assumes a fresh OS card.

---

## Step 2 — First boot

1. Connect Ethernet (recommended) or rely on the configured Wi-Fi.
2. Power on the Pi. Wait 2–3 minutes (first boot expands the filesystem).
3. Find its IP from your router's DHCP list, or from another Linux machine:
   ```bash
   sudo nmap -sn 10.193.202.0/24 | grep -i raspberry
   # or
   arp -a | grep -i 'dc:a6:32\|e4:5f:01\|2a:cf:0b'
   ```
4. SSH in:
   ```bash
   ssh <TARGET_USER>@<LAN_IP>
   ```

---

## Step 3 — Confirm the OS side is ready

```bash
hostname                       # should be <HOSTNAME>
ip -brief addr                 # confirm LAN IP
sudo raspi-config nonint get_i2c   # 0 = enabled
sudo raspi-config nonint get_spi   # 0 = enabled
i2cdetect -y 1                 # Pironman OLED should show 3c (needs i2c-tools)
sudo apt update && sudo apt -y full-upgrade
sudo reboot
```

---

## Step 4 — Hand off to the setup script

Copy `server.conf`, `setup-server.sh` and the installer (if using Pironman) to the Pi:

```bash
scp server.conf setup-server.sh <TARGET_USER>@<LAN_IP>:~/server-build/
scp /tmp/pironman5-install.sh   <TARGET_USER>@<LAN_IP>:~/server-build/   # optional
ssh <TARGET_USER>@<LAN_IP>
cd ~/server-build
chmod +x setup-server.sh
nano server.conf              # set HDD_UUID, passwords, feature flags
sudo ./setup-server.sh
```

---

## Pi-specific notes
- Docker storage stays on the SD card (ext4/overlay2). NTFS cannot host overlayfs.
- If the Pi has an NVMe HAT, check `lsblk` before choosing `HDD_UUID`.
- OLED settings are re-applied by the watchdog created in `setup-server.sh`.
- The OLED shows the `mix` page (IP + CPU/RAM/temp) with sleep disabled.
- If you want the PWM fan to spin continuously (not only when hot), set
  `ENABLE_ALWAYS_ON_FAN="yes"` in `server.conf`. Pi OS uses `step_wise` thermal
  control, which turns the fan off at idle; the watchdog re-applies level 3
  every second. Check with `cat /sys/class/thermal/cooling_device0/cur_state`.
