# Home Server Build — Raspberry Pi 5 / Old Laptop (Ubuntu Server)

This package installs the OS (separate guides), then runs **one script** that
sets up Docker, services, storage, sharing and remote access.

## Files

| File | Purpose |
|---|---|
| `01-INSTALL-PI.md` | Flash/install Raspberry Pi OS on the Pi 5 (headless) |
| `02-INSTALL-UBUNTU-SERVER.md` | Install Ubuntu Server on an old laptop |
| `server.conf` | All settings and passwords — **edit this first**, keep it private |
| `setup-server.sh` | Post-OS setup: Docker, containers, Samba, Tailscale, OLED |
| `SETUP-GUIDE.md` | This document |

---

## Order of work

1. **Install the OS**
   - Pi → follow `01-INSTALL-PI.md`
   - Old laptop → follow `02-INSTALL-UBUNTU-SERVER.md`
2. **Confirm SSH works** from your admin machine.
3. **Copy this folder** to the machine:
   ```bash
   scp -r server-build <USER>@<IP>:~/
   ```
4. **Edit `server.conf`** on the target machine:
   ```bash
   cd ~/server-build
   chmod 600 server.conf
   nano server.conf
   ```
5. **Run the setup script:**
   ```bash
   chmod +x setup-server.sh
   sudo ./setup-server.sh
   ```
6. **Verify:**
   ```bash
   sudo ./setup-server.sh --verify-only
   ```

---

## What `setup-server.sh` does (in order)

1. Reads `server.conf`, re-executes as root, logs to `/var/log/server-build.log`.
2. Sets hostname, timezone, installs `curl git python3 ufw`, enables SSH.
3. **Takes a baseline snapshot** of existing HDD data before any change.
4. Mounts the external HDD via `/etc/fstab` (backs up fstab first).
   - NTFS uses `force` — no `chkdsk`, no repair, no data touched.
5. Creates the **only** new folder tree: `<mount>/homeserver/`.
6. Installs Docker and starts enabled containers (`--restart unless-stopped`):
   - Portainer, Jellyfin, qBittorrent, Nextcloud
7. Configures Portainer admin and qBittorrent password via their APIs.
8. Installs Samba and shares **only** `homeserver/`.
9. On a Pi with Pironman: applies OLED `mix` page + watchdog timer.
10. Optionally installs Tailscale / enables Funnel for Nextcloud.
11. Opens firewall ports and prints the final access list.

### Idempotency
Re-running is safe: existing containers are started (not recreated), fstab lines
and Samba share are added only if missing, configs are backed up before edits.

---

## `server.conf` reference

| Key | Meaning | Example |
|---|---|---|
| `TARGET_USER` | Linux user created during OS install | `xoker` |
| `HOSTNAME` | Hostname (set during OS install, re-applied) | `xoker` |
| `TIMEZONE` | System timezone | `Asia/Kolkata` |
| `LAN_IP` | Current LAN IP (used in URLs / trusted domains) | `192.168.1.50` |
| `HDD_UUID` | External disk UUID from `lsblk -f`; empty = no disk | `683ECD...` |
| `MOUNT_LABEL` | Mount folder under `/media/<user>/` | `New Volume` |
| `HDD_FSTYPE` | Filesystem of external disk | `ntfs3` / `ext4` |
| `SKIP_HDD` | `yes` skips all disk work | `no` |
| `ENABLE_*` | Feature toggles (`yes`/`no`, OLED also `auto`) | `yes` |
| `ENABLE_ALWAYS_ON_FAN` | Pi only — keep PWM fan spinning regardless of temp | `no` |
| `PWM_FAN_LEVEL` | Fan level for the always-on watchdog (0–4) | `3` |
| `PIRONMAN_INSTALLER` | Path to official installer if not installed yet | `/tmp/pironman5-install.sh` |
| `ADMIN_PASSWORD` | Portainer + Nextcloud admin | `CHANGE_ME_ADMIN_PASS` |
| `QB_PASSWORD` | qBittorrent WebUI (min 6 chars) | `CHANGE_ME_QB_PASS` |
| `SAMBA_PASSWORD` | Samba password for `TARGET_USER` | `CHANGE_ME_SAMBA_PASS` |
| `TAILSCALE_HOSTNAME` | Tailnet DNS name for Nextcloud trust | `your-host.ts.net` |

> **Security:** copy `server.conf.example` to `server.conf` and keep the real
> file private (`chmod 600`). `server.conf` is gitignored and must never be
> committed. Rotate any password that was ever pushed to GitHub.

---

## Resulting access

Replace `<IP>` with the LAN IP (or Tailscale IP / public hostname if enabled):

| Service | Address | Login |
|---|---|---|
| SSH | `ssh <USER>@<IP>` | OS user password / SSH key |
| Samba | `\\<IP>\homeserver` | `TARGET_USER` / `SAMBA_PASSWORD` |
| Portainer | `http://<IP>:9000` | `admin` / `ADMIN_PASSWORD` |
| Jellyfin | `http://<IP>:8096` | first-run wizard |
| qBittorrent | `http://<IP>:8080` | `admin` / `QB_PASSWORD` |
| Nextcloud | `http://<IP>:8082` | `admin` / `ADMIN_PASSWORD` |
| Pironman dashboard (Pi) | `http://<IP>:34001` | none |

---

## Safety rules (do not break these)

- Never format, delete, rename, `rm -rf`, `chown -R`, or repair existing disk data.
- All new files go only under `<mount>/homeserver/`.
- `force` is used for dirty NTFS instead of a repair.
- Config backups are written as `*.bak-server-build`.
- Baseline snapshot: `/var/lib/server-build/hdd-baseline.txt`.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `volume is dirty`, disk not mounted | `force` is already in fstab; check cable/UUID. Do not repair. |
| Docker permission denied | `newgrp docker` or re-login (user added to docker group) |
| Nextcloud 400 on Tailnet URL | Set `TAILSCALE_HOSTNAME` and re-run the script |
| Portainer setup token missing | New token printed on each restart until admin exists; check `docker logs portainer` |
| qBittorrent "password too short" | Use 6+ chars in `QB_PASSWORD` |
| OLED reverts after reboot | Check `oled-ip-watchdog.timer` is active |
| PWM fan not spinning on Pi | On Pi OS the kernel governor owns the fan. Set `ENABLE_ALWAYS_ON_FAN="yes"` and re-run; or on the live Pi run `sudo systemctl enable --now pwm-fan-always.service` |
| Laptop sleeps when lid closed | Apply `HandleLidSwitch=ignore` from guide 2 |
| No internet on captive network | Use the separate `portal.sh` / `portal.bat` scripts |
