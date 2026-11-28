# 2. OS Installation — Old Laptop (Ubuntu Server)

Do this **before** running `setup-server.sh`. Goal: laptop boots Ubuntu Server,
is on the network, stays awake with the lid closed, and accepts SSH.

---

## What you need
- Old laptop (x86_64, 2 GB RAM minimum, 8 GB+ recommended)
- USB stick (8 GB+) for the installer
- Ethernet cable or Wi-Fi credentials
- A second device to SSH from

---

## Step 1 — Create the installer USB

**Linux (Etcher or dd):**
```bash
# identify USB stick carefully with: lsblk
sudo dd if=ubuntu-24.04-live-server-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

**Windows:** use **Rufus** → select ISO → partition scheme GPT → start.

---

## Step 2 — Install Ubuntu Server

1. Plug in USB, power on, choose **Boot from USB** (F12/F2/Esc depending on laptop).
2. Select **Install Ubuntu Server**.
3. Keyboard/language as preferred.
4. Network: configure Wi-Fi if needed, or plug Ethernet.
5. Storage:
   - If the laptop has **only its own disk** → use the whole disk.
   - If there is **an existing disk with data you must keep** → choose **manual
     partitioning**, create only the OS partitions in free space, and do **not**
     format or touch existing partitions. Stop and snapshot first if unsure.
6. Create your account:
   - Your name: `<NAME>`
   - Username: `<TARGET_USER>` (must match `server.conf`)
   - Password: `<USER_PASSWORD>`
   - ✅ Require password to unlock
7. ✅ **Install OpenSSH server** (checkbox on the software page).
8. Do not install extra snaps you don't need. Reboot when prompted.

---

## Step 3 — First boot fixes

Log in at the console, or SSH from another machine:
```bash
ssh <TARGET_USER>@<LAN_IP>
```

### Keep it awake with the lid closed
```bash
sudo cp /etc/systemd/logind.conf /etc/systemd/logind.conf.bak
sudo sed -i 's/^#HandleLidSwitch=.*/HandleLidSwitch=ignore/' /etc/systemd/logind.conf
sudo sed -i 's/^#HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=ignore/' /etc/systemd/logind.conf
sudo systemctl restart systemd-logind
```

### Network / IP
```bash
ip -brief addr
hostname
```
Reserve a static DHCP lease for the laptop in your router, or set a static IP
via Netplan in `/etc/netplan/50-cloud-init.yaml`:
```yaml
network:
  version: 2
  ethernets:
    enp0s25:
      addresses: [<LAN_IP>/24]
      routes:
        - to: default
          via: 10.193.202.170
      nameservers:
        addresses: [8.8.8.8, 1.1.1.1]
```
```bash
sudo netplan apply
```

### Base update
```bash
sudo apt update && sudo apt -y full-upgrade
sudo reboot
```

---

## Step 4 — Hand off to the setup script

```bash
scp server.conf setup-server.sh <TARGET_USER>@<LAN_IP>:~/server-build/
ssh <TARGET_USER>@<LAN_IP>
cd ~/server-build
chmod +x setup-server.sh
nano server.conf             # set HDD_UUID (external disk), passwords, flags
sudo ./setup-server.sh
```

---

## Laptop-specific notes
- There is no OLED/pironman step — the script auto-detects non-Pi and skips it.
- If the laptop has **no external HDD**, set `SKIP_HDD="yes"` in `server.conf`;
  the script then skips all disk work but still installs Docker/services using
  local disk folders under `~/homeserver`.
- Put the laptop on a stable power source; disable sleep in BIOS as well if available.
- Wi-Fi on some older laptops drops — Ethernet is strongly recommended for a server.
