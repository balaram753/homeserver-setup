#!/usr/bin/env bash
# ==============================================================================
# setup-server.sh — post-OS server setup
#
# Works on: Raspberry Pi OS, Ubuntu Server, Debian (apt), and with basic support
# for Arch/Fedora/Alpine. Run ONLY after the OS is installed and SSH works.
# Reads server.conf next to this script. Never deletes/formats existing data;
# all new files live under <mount>/homeserver/.
#
# Usage: sudo ./setup-server.sh [--config FILE] [--verify-only] [--help]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SERVER_CONF="${SERVER_CONF:-$SCRIPT_DIR/server.conf}"
VERIFY_ONLY=0
ORIG_ARGS=("$@")   # preserve for the sudo re-exec below (the loop uses shift)

while (($#)); do
    case "$1" in
        --config) SERVER_CONF="$2"; shift 2 ;;
        --verify-only) VERIFY_ONLY=1; shift ;;
        -h|--help)
            echo "Usage: sudo $0 [--config FILE] [--verify-only] [--help]"
            exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

[[ -r "$SERVER_CONF" ]] || { echo "ERROR: config not readable: $SERVER_CONF" >&2; exit 1; }
# shellcheck disable=SC1090
. "$SERVER_CONF"

# Re-exec as root if needed (keeps SUDO_USER so we know the target user).
if [[ $EUID -ne 0 ]]; then
    exec sudo -E "$0" "${ORIG_ARGS[@]}"
fi

TARGET_USER="${TARGET_USER:-${SUDO_USER:-$(id -un)}}"
TIMEZONE="${TIMEZONE:-Asia/Kolkata}"
SKIP_HDD="${SKIP_HDD:-no}"
MOUNT_POINT="/media/${TARGET_USER}/${MOUNT_LABEL:-New Volume}"
HS="${MOUNT_POINT}/homeserver"
STATE_DIR="/var/lib/server-build"
LOG="/var/log/server-build.log"

mkdir -p "$STATE_DIR"
touch "$LOG"

log()  { printf '\n[*] %s\n' "$*" | tee -a "$LOG"; }
warn() { printf '[!] %s\n' "$*" | tee -a "$LOG" >&2; }
ok()   { printf '[+] %s\n' "$*" | tee -a "$LOG"; }

backup_file() {
    [[ -f "$1" ]] && cp -p "$1" "${1}.bak-server-build" || true
}

append_if_missing() {
    local file="$1" line="$2"
    grep -qF -- "$line" "$file" 2>/dev/null || printf '%s\n' "$line" >> "$file"
}

install_pkgs() {
    local pkgs=("$@")
    if command -v apt-get >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}"
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y "${pkgs[@]}"
    elif command -v pacman >/dev/null 2>&1; then
        pacman -S --noconfirm "${pkgs[@]}"
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache "${pkgs[@]}"
    else
        warn "No supported package manager found. Install manually: ${pkgs[*]}"
    fi
}

is_pi() {
    [[ -r /proc/device-tree/model ]] && grep -qi 'raspberry pi' /proc/device-tree/model && return 0
    grep -qi 'raspberry pi' /proc/cpuinfo 2>/dev/null && return 0
    return 1
}

container_exists() { docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$1"; }
container_running() { docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$1"; }

start_container() {
    local name="$1"; shift
    if container_exists "$name"; then
        container_running "$name" || docker start "$name" >/dev/null
        ok "container $name already configured"
    else
        docker run -d --name "$name" --restart unless-stopped "$@" >/dev/null
        ok "started container $name"
    fi
}

# ---------------------------------------------------------------- verify mode
if (( VERIFY_ONLY )); then
    log "VERIFY ONLY"
    echo "Disk:      $(findmnt -T "$MOUNT_POINT" -o TARGET,SOURCE,FSTYPE 2>/dev/null || echo 'not mounted')"
    for s in docker smbd nmbd pironman5 tailscaled oled-ip-watchdog.timer; do
        printf '%-24s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || echo inactive)"
    done
    docker ps --format '{{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null || true
    for p in 9000 8096 8080 8082; do
        printf 'port %-6s ' "$p"; curl -s -o /dev/null -w 'HTTP %{http_code}\n' --max-time 5 "http://127.0.0.1:$p" || true
    done
    exit 0
fi

log "SERVER SETUP START  $(date '+%F %T')"
if is_pi; then log "Detected: Raspberry Pi"; else log "Detected: non-Pi Linux ($(uname -m))"; fi

# ---------------------------------------------------------------- base system
log "Base system: hostname, timezone, essentials"
hostnamectl set-hostname "$HOSTNAME" 2>/dev/null || true
timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true
install_pkgs curl git python3 ca-certificates ufw

# SSH key from an admin laptop can be added later with ssh-copy-id.
if ! systemctl is-active --quiet ssh 2>/dev/null; then
    systemctl enable --now ssh 2>/dev/null || systemctl enable --now sshd 2>/dev/null || true
fi

# ---------------------------------------------------------------- HDD + safety
if [[ "$SKIP_HDD" != "yes" && -n "${HDD_UUID:-}" ]]; then
    log "Preparing external HDD"
    mkdir -p "$MOUNT_POINT"

    # Baseline snapshot of EXISTING data before any change.
    if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        {
            echo "=== baseline $(date '+%F %T') ==="
            ls -la "$MOUNT_POINT"
            du -sh "$MOUNT_POINT"
            find "$MOUNT_POINT" -maxdepth 2 -type f | wc -l
        } > "$STATE_DIR/hdd-baseline.txt"
        ok "baseline saved: $STATE_DIR/hdd-baseline.txt"
    fi

    backup_file /etc/fstab
    case "$HDD_FSTYPE" in
        ntfs3|ntfs) OPTS="defaults,nofail,force,uid=1000,gid=1000" ;;
        *)          OPTS="defaults,nofail,uid=1000,gid=1000" ;;
    esac
    FSTAB_LINE="UUID=${HDD_UUID}  ${MOUNT_POINT}  ${HDD_FSTYPE}  ${OPTS}  0  0"
    append_if_missing /etc/fstab "$FSTAB_LINE"

    if ! mountpoint -q "$MOUNT_POINT"; then
        mount -a 2>/dev/null || warn "mount -a failed; drive may need attention (no repair was run)"
    fi
    findmnt -T "$MOUNT_POINT" >/dev/null 2>&1 && ok "HDD mounted at $MOUNT_POINT" \
        || warn "HDD not mounted — check UUID and cable. No data was changed."
fi

# ---------------------------------------------------------------- folders
if [[ "$SKIP_HDD" != "yes" ]]; then
    log "Creating new folder tree under homeserver/ only"
    mkdir -p "$HS"/{downloads,backups,docker,shares,documents} \
             "$HS/media"/{movies,tv,music,photos} \
             "$HS/cloud" \
             "$HS/docker"/{portainer/data,jellyfin/config,jellyfin/cache,qbittorrent/config,nextcloud/html}
    chown -R "${TARGET_USER}:${TARGET_USER}" "$HS" 2>/dev/null || true
    ok "folder tree ready: $HS"
fi

# ---------------------------------------------------------------- Docker
if [[ "${ENABLE_DOCKER:-yes}" == "yes" ]]; then
    if ! command -v docker >/dev/null 2>&1; then
        log "Installing Docker"
        curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
        sh /tmp/get-docker.sh >/dev/null 2>&1 || warn "Docker install failed"
    else
        ok "Docker already installed ($(docker version --format '{{.Server.Version}}' 2>/dev/null))"
    fi
    systemctl enable --now docker 2>/dev/null || true
    usermod -aG docker "$TARGET_USER" 2>/dev/null || true
fi

# ---------------------------------------------------------------- containers
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && [[ "$SKIP_HDD" != "yes" ]]; then

    if [[ "${ENABLE_PORTAINER:-no}" == "yes" ]]; then
        log "Portainer"
        start_container portainer \
            -p 9000:9000 \
            -v /var/run/docker.sock:/var/run/docker.sock \
            -v "$HS/docker/portainer/data:/data" \
            portainer/portainer-ce:lts
        sleep 5
        TOKEN=$(docker logs portainer 2>&1 | grep -o 'setup_token=[a-f0-9]*' | tail -1 | cut -d= -f2 || true)
        if [[ -n "$TOKEN" ]] && [[ ${#ADMIN_PASSWORD} -ge 8 ]]; then
            ALREADY=$(curl -s -X POST http://127.0.0.1:9000/api/auth -H 'Content-Type: application/json' \
                -d "{\"Username\":\"admin\",\"Password\":\"${ADMIN_PASSWORD}\"}" 2>/dev/null || true)
            [[ "$ALREADY" == *jwt* ]] || \
                curl -s -X POST http://127.0.0.1:9000/api/users/admin/init \
                    -H "X-Setup-Token: $TOKEN" -H 'Content-Type: application/json' \
                    -d "{\"username\":\"admin\",\"password\":\"${ADMIN_PASSWORD}\"}" >/dev/null 2>&1 || true
            ok "Portainer admin initialised (admin / ${ADMIN_PASSWORD})"
        fi
    fi

    if [[ "${ENABLE_JELLYFIN:-no}" == "yes" ]]; then
        log "Jellyfin"
        GPUARG=()
        [[ -e /dev/dri/card0 ]] && GPUARG=(--device /dev/dri:/dev/dri)
        start_container jellyfin \
            -p 8096:8096 "${GPUARG[@]}" \
            -v "$HS/docker/jellyfin/config:/config" \
            -v "$HS/docker/jellyfin/cache:/cache" \
            -v "$HS/media:/media" \
            jellyfin/jellyfin:latest
    fi

    if [[ "${ENABLE_QBITTORRENT:-no}" == "yes" ]]; then
        log "qBittorrent"
        start_container qbittorrent \
            -p 8080:8080 \
            -e PUID=1000 -e PGID=1000 -e TZ="$TIMEZONE" -e WEBUI_PORT=8080 \
            -v "$HS/docker/qbittorrent/config:/config" \
            -v "$HS/downloads:/downloads" \
            linuxserver/qbittorrent:latest
        if [[ ${#QB_PASSWORD} -ge 6 ]]; then
            sleep 6
            TEMP=$(docker logs qbittorrent 2>&1 | grep 'temporary password' | tail -1 | awk '{print $NF}' || true)
            if [[ -n "$TEMP" ]]; then
                curl -s -c /tmp/qb-cookie -d "username=admin&password=$TEMP" \
                    http://127.0.0.1:8080/api/v2/auth/login >/dev/null 2>&1 || true
                curl -s -b /tmp/qb-cookie \
                    -d "json={\"web_ui_password\":\"${QB_PASSWORD}\"}" \
                    http://127.0.0.1:8080/api/v2/app/setPreferences >/dev/null 2>&1 || true
                docker restart qbittorrent >/dev/null 2>&1 || true
                ok "qBittorrent password set (admin / ${QB_PASSWORD})"
            fi
        else
            warn "QB_PASSWORD must be 6+ characters; skipped setting it"
        fi
    fi

    if [[ "${ENABLE_NEXTCLOUD:-no}" == "yes" ]]; then
        log "Nextcloud"
        start_container nextcloud \
            -p 8082:80 \
            -e SQLITE_DATABASE=nextcloud \
            -e NEXTCLOUD_ADMIN_USER=admin \
            -e NEXTCLOUD_ADMIN_PASSWORD="${ADMIN_PASSWORD}" \
            -e NEXTCLOUD_TRUSTED_DOMAINS="${LAN_IP} localhost ${TAILSCALE_HOSTNAME:-}" \
            -e NEXTCLOUD_DATA_DIR=/mnt/datafiles \
            -v "$HS/docker/nextcloud/html:/var/www/html" \
            -v "$HS/cloud:/mnt/datafiles" \
            nextcloud:latest
        sleep 10
        if [[ -n "${TAILSCALE_HOSTNAME:-}" ]]; then
            docker exec --user www-data nextcloud php occ config:system:set trusted_domains 3 --value="${TAILSCALE_HOSTNAME}" >/dev/null 2>&1 || true
        fi
        ok "Nextcloud ready on port 8082"
    fi
fi

# ---------------------------------------------------------------- Samba
if [[ "${ENABLE_SAMBA:-no}" == "yes" ]]; then
    log "Samba — sharing only homeserver/"
    install_pkgs samba
    backup_file /etc/samba/smb.conf
    id -u "$TARGET_USER" >/dev/null 2>&1 || useradd -m "$TARGET_USER"
    printf '%s\n%s\n' "$SAMBA_PASSWORD" "$SAMBA_PASSWORD" | smbpasswd -s -a "$TARGET_USER" >/dev/null 2>&1 || true
    smbpasswd -e "$TARGET_USER" >/dev/null 2>&1 || true
    if [[ "$SKIP_HDD" != "yes" ]] && ! grep -q '^\[homeserver\]' /etc/samba/smb.conf 2>/dev/null; then
        cat >> /etc/samba/smb.conf <<EOF

[homeserver]
   path = ${HS}
   browseable = yes
   read only = no
   valid users = ${TARGET_USER}
   create mask = 0775
   directory mask = 0775
EOF
    fi
    systemctl disable samba-ad-dc >/dev/null 2>&1 || true
    systemctl enable --now smbd nmbd 2>/dev/null || true
    ok "Samba ready: \\\\${LAN_IP}\\homeserver"
fi

# ---------------------------------------------------------------- OLED (Pi only)
if is_pi; then
    case "${ENABLE_OLED:-auto}" in
        no) : ;;
        *)
            if ! command -v pironman5 >/dev/null 2>&1 && [[ -n "${PIRONMAN_INSTALLER:-}" && -f "$PIRONMAN_INSTALLER" ]]; then
                log "Installing Pironman 5"
                bash "$PIRONMAN_INSTALLER" --variant base >/dev/null 2>&1 || warn "Pironman installer failed"
            fi
            if command -v pironman5 >/dev/null 2>&1; then
                log "Applying OLED: mix page, sleep 0"
                pironman5 -oe true -os 0 -op mix >/dev/null 2>&1 || true
                cat > /usr/local/bin/oled-ip-apply <<'EOF'
#!/usr/bin/env bash
pironman5 -oe true -os 0 -op mix
EOF
                chmod +x /usr/local/bin/oled-ip-apply
                cat > /etc/systemd/system/oled-ip-watchdog.service <<'EOF'
[Unit]
Description=Reapply Pironman OLED settings
After=pironman5.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/oled-ip-apply
EOF
                cat > /etc/systemd/system/oled-ip-watchdog.timer <<'EOF'
[Unit]
Description=OLED settings watchdog
[Timer]
OnBootSec=30s
OnUnitActiveSec=5min
[Install]
WantedBy=timers.target
EOF
                systemctl daemon-reload
                systemctl enable --now oled-ip-watchdog.timer >/dev/null 2>&1 || true
                ok "OLED watchdog active"
            else
                warn "pironman5 not found; OLED skipped"
            fi
            ;;
    esac
fi

# ---------------------------------------------------------------- always-on fan (Pi only)
if is_pi && [[ "${ENABLE_ALWAYS_ON_FAN:-no}" == "yes" ]]; then
    log "Installing always-on PWM fan watchdog"
    cat > /usr/local/bin/pwm-fan-always.sh <<'EOF'
#!/usr/bin/env bash
# Keep the Pironman 5 PWM fan spinning regardless of CPU temperature.
LEVEL="${PWM_FAN_LEVEL:-3}"
find_pwm_fan() {
    for d in /sys/class/thermal/cooling_device*; do
        [ -r "$d/type" ] || continue
        [ "$(cat "$d/type" 2>/dev/null)" = "pwm-fan" ] && { printf '%s' "$d/cur_state"; return 0; }
    done
    return 1
}
DEV=$(find_pwm_fan) || { echo "pwm-fan cooling device not found" >&2; exit 1; }
while true; do
    printf '%s' "$LEVEL" > "$DEV" 2>/dev/null || true
    sleep 1
done
EOF
    chmod +x /usr/local/bin/pwm-fan-always.sh
    cat > /etc/systemd/system/pwm-fan-always.service <<EOF
[Unit]
Description=Keep Pironman 5 PWM fan always on
After=pironman5.service

[Service]
Type=simple
Environment=PWM_FAN_LEVEL=${PWM_FAN_LEVEL:-3}
ExecStart=/usr/local/bin/pwm-fan-always.sh
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now pwm-fan-always.service >/dev/null 2>&1 || true
    ok "always-on fan active at level ${PWM_FAN_LEVEL:-3}"
fi

# ---------------------------------------------------------------- Tailscale
if [[ "${ENABLE_TAILSCALE:-no}" == "yes" ]]; then
    if ! command -v tailscale >/dev/null 2>&1; then
        log "Installing Tailscale"
        curl -fsSL https://tailscale.com/install.sh -o /tmp/tailscale-install.sh
        sh /tmp/tailscale-install.sh >/dev/null 2>&1 || warn "Tailscale install failed"
    fi
    systemctl enable --now tailscaled 2>/dev/null || true
    if tailscale status 2>&1 | grep -qi 'logged out'; then
        AUTH=$(timeout 20 tailscale up 2>&1 | grep -o 'https://login.tailscale.com/a/[a-f0-9]*' | head -1 || true)
        if [[ -n "$AUTH" ]]; then
            warn "Open this to authenticate Tailscale: $AUTH"
        else
            warn "Run manually: sudo tailscale up"
        fi
    else
        ok "Tailscale IP: $(tailscale ip -4 2>/dev/null || echo unknown)"
    fi

    if [[ "${ENABLE_FUNNEL:-no}" == "yes" ]] && ! tailscale status 2>&1 | grep -qi 'logged out'; then
        tailscale funnel --bg 8082 >/dev/null 2>&1 || warn "Funnel failed — enable it once at https://login.tailscale.com/f/funnel"
        tailscale funnel status 2>/dev/null || true
    fi
fi

# ---------------------------------------------------------------- firewall
if command -v ufw >/dev/null 2>&1; then
    for p in 22 445 9000 8096 8080 8082; do ufw allow "${p}/tcp" >/dev/null 2>&1 || true; done
    ufw --force enable >/dev/null 2>&1 || true
fi

# ---------------------------------------------------------------- done
log "SETUP COMPLETE"
echo
echo "================ ACCESS ================"
echo "SSH:          ssh ${TARGET_USER}@${LAN_IP}"
[[ "${ENABLE_SAMBA:-no}" == "yes" ]] && echo "Samba:        \\\\${LAN_IP}\\homeserver  (${TARGET_USER} / ${SAMBA_PASSWORD})"
[[ "${ENABLE_PORTAINER:-no}" == "yes" ]] && echo "Portainer:    http://${LAN_IP}:9000  (admin / ${ADMIN_PASSWORD})"
[[ "${ENABLE_JELLYFIN:-no}" == "yes" ]] && echo "Jellyfin:     http://${LAN_IP}:8096"
[[ "${ENABLE_QBITTORRENT:-no}" == "yes" ]] && echo "qBittorrent:  http://${LAN_IP}:8080  (admin / ${QB_PASSWORD})"
[[ "${ENABLE_NEXTCLOUD:-no}" == "yes" ]] && echo "Nextcloud:    http://${LAN_IP}:8082  (admin / ${ADMIN_PASSWORD})"
[[ -n "${TAILSCALE_HOSTNAME:-}" ]] && echo "Public cloud: https://${TAILSCALE_HOSTNAME}"
echo "========================================"
echo
echo "Verify anytime: sudo $0 --verify-only"
echo "Log: $LOG"
