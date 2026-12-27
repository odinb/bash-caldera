#!/bin/bash
# Script: install_Caldera_pi.sh
# Purpose: install/configure Caldera Music Headless on Raspberry Pi OS Trixie
#          (Raspberry Pi 3/4/5, 64-bit recommended; armv7 also supported by Caldera).
# Needs to be run as the root user: sudo bash install_Caldera_pi.sh
#
# Options:
#   --stable      Use the Caldera stable/current channel (default on fresh install)
#   --beta        Use the Caldera beta channel
#   --airplay     Install/offer AirPlay 2 (shairport-sync + nqptp from source)
#   --no-airplay  Skip the AirPlay 2 section
#   -h, --help    Show this help
#
# This script is based on install_Plexamp_pi.sh, updated for Trixie and Caldera.
# DietPi support is intentionally omitted.
#
# Revision update: 2026-12-18 - Initial Caldera version for Raspberry Pi OS Trixie.
#                                Idempotent config edits + first-run .orig backups.
#                                Stable/beta channel handling + update prompts.
#                                Updated HAT overlays, bit-perfect defaults.
#                                Optional AirPlay 2 via source-built nqptp/shairport-sync.
# Revision update: 2026-12-26 - Fix AirPlay shairport-sync version detection for
#                                two-part versions (e.g. 5.9), preventing false
#                                upgrade prompts; show AirPlay version in MOTD.
#                                Recommend reboot after Caldera install/update/
#                                preference change and after OS updates that
#                                upgrade kernel/firmware/bootloader packages.
# Revision update: 2026-12-27 - OS settings umbrella; specific Caldera version option (--version);
#                                expanded HAT menus/detection, USB/mixer checks; shared player
#                                name; caldera-music PATH wrapper; beta bit-perfect/Web UI info;
#                                misc AirPlay/group/output fixes.

usage() {
    cat <<'EOF'
Usage: sudo bash install_Caldera_pi.sh [--stable | --beta] [--airplay | --no-airplay]

  --stable      Install/update Caldera from the stable channel
  --beta        Install/update Caldera from the beta channel
  --airplay     Build/install AirPlay 2 support without the initial opt-in question
  --no-airplay  Skip the AirPlay 2 section
  -h, --help    Show this help

When re-run, the script remembers the installed Caldera channel and asks whether
to keep it, update it, or switch between stable and beta.
EOF
}

CLI_CHANNEL=""
CLI_AIRPLAY=""
while [ $# -gt 0 ]; do
    case "$1" in
        --stable)     CLI_CHANNEL="stable"; shift ;;
        --beta)       CLI_CHANNEL="beta"; shift ;;
        --airplay)    CLI_AIRPLAY="yes"; shift ;;
        --no-airplay) CLI_AIRPLAY="no"; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

# ============================================================
# Root check
if [ "$(id -u)" -ne 0 ]; then
    echo "This script must be run as root. Use: sudo bash $0"
    exit 1
fi

# ============================================================
# Variables / helpers
CALDERA_INSTALL_URL="https://releases.caldera.homes/music/headless/install.sh"
CALDERA_LATEST_URL="https://releases.caldera.homes/music/headless/latest/latest.json"
CALDERA_BETA_URL="https://releases.caldera.homes/music/headless/beta/latest/latest.json"
AIRPLAY_SP_REPO="https://github.com/mikebrady/shairport-sync.git"
AIRPLAY_NQ_REPO="https://github.com/mikebrady/nqptp.git"
AIRPLAY_SP_LATEST_URL="https://github.com/mikebrady/shairport-sync/releases/latest"
AIRPLAY_NQ_LATEST_URL="https://github.com/mikebrady/nqptp/releases/latest"

REBOOT_REQUIRED=false
HOST=$(hostname 2>/dev/null || hostname -s)
CALDERA_CHANGED=false
OS_REBOOT_RECOMMENDED=false
AUDIO_CONFIG_PERFORMED=false
AIRPLAY_INSTALLED_BY_SCRIPT=false
PLAYER_NAME=""
USER=""
USER_HOME=""
USER_UID=""
USER_GID=""

backup_once() {
    local file="$1"
    [ -e "$file" ] || return 0
    local backup="${file}.orig"
    if [ ! -e "$backup" ]; then
        cp -a -- "$file" "$backup" && echo "Backed up $file -> $backup"
    fi
}

ensure_pkg() {
    local pkg="$1"
    if ! dpkg -s "$pkg" >/dev/null 2>&1; then
        echo "Installing $pkg..."
        apt-get install -y "$pkg" >/dev/null 2>&1 || {
            echo "Failed to install $pkg"
            return 1
        }
        echo "$pkg installed"
    else
        echo "$pkg is already installed"
    fi
}

ensure_cmd() {
    local cmd="$1" pkg="$2"
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo ""
        echo "--== Installing $pkg ($cmd) ==--"
        apt-get install -y "$pkg" >/dev/null 2>&1 || {
            echo "Failed to install $pkg"
            return 1
        }
        echo "$pkg installed"
    else
        echo "$cmd is already installed"
    fi
}

as_user() {
    local home="${USER_HOME:-/home/$USER}"
    local uid="${USER_UID:-$(id -u "$USER")}"
    runuser -u "$USER" -- env \
        HOME="$home" \
        USER="$USER" \
        LOGNAME="$USER" \
        PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        "$@"
}

ensure_user_systemd() {
    local home="${USER_HOME:-/home/$USER}"
    local uid="${USER_UID:-$(id -u "$USER")}"
    loginctl enable-linger "$USER" >/dev/null 2>&1 || true

    if [ ! -S "/run/user/$uid/bus" ]; then
        echo "Starting systemd user manager for $USER..."
        systemctl start "user@${uid}.service" >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            [ -S "/run/user/$uid/bus" ] && break
            sleep 0.5
        done
    fi

    if [ ! -d "/run/user/$uid" ]; then
        mkdir -p "/run/user/$uid"
        chown "$USER:$USER" "/run/user/$uid"
        chmod 700 "/run/user/$uid"
    fi

    if [ ! -S "/run/user/$uid/bus" ]; then
        echo "ERROR: systemd user session bus is not available for $USER."
        echo "Please log in as $USER (or reboot) and re-run the script."
        return 1
    fi
    return 0
}

# Semver precedence comparison from the official Caldera scripts.
# ver_gt A B - exit 0 iff A > B.
ver_gt() {
    [[ "$1" == "$2" ]] && return 1
    local acore="${1%%-*}" bcore="${2%%-*}" apre="" bpre=""
    [[ "$1" != "$acore" ]] && apre="${1#*-}"
    [[ "$2" != "$bcore" ]] && bpre="${2#*-}"
    local IFS='.'
    local -a a=($acore) b=($bcore) ap=($apre) bp=($bpre)
    local i ai bi
    for i in 0 1 2; do
        ai=${a[i]:-0}; bi=${b[i]:-0}
        ((10#$ai > 10#$bi)) && return 0
        ((10#$ai < 10#$bi)) && return 1
    done
    [[ -z "$apre" && -z "$bpre" ]] && return 1
    [[ -z "$apre" ]] && return 0
    [[ -z "$bpre" ]] && return 1
    local n=${#ap[@]}; ((${#bp[@]} > n)) && n=${#bp[@]}
    local x y
    for ((i = 0; i < n; i++)); do
        x="${ap[i]-}"; y="${bp[i]-}"
        [[ -z "$x" && -n "$y" ]] && return 1
        [[ -n "$x" && -z "$y" ]] && return 0
        [[ "$x" == "$y" ]] && continue
        if [[ "$x" =~ ^[0-9]+$ && "$y" =~ ^[0-9]+$ ]]; then
            ((10#$x > 10#$y)) && return 0 || return 1
        fi
        [[ "$x" =~ ^[0-9]+$ ]] && return 1
        [[ "$y" =~ ^[0-9]+$ ]] && return 0
        [[ "$x" > "$y" ]] && return 0 || return 1
    done
    return 1
}

fetch_caldera_version() {
    local url="$1"
    curl -fsSL "$url" 2>/dev/null \
        | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -1
}

fetch_github_latest_tag() {
    local url="$1"
    curl -fsSLI -o /dev/null -w '%{url_effective}' "$url" 2>/dev/null \
        | sed 's#.*/##' | tr -d '\r'
}

detect_config_path() {
    if [ -f /boot/firmware/config.txt ]; then
        CNFFILE="/boot/firmware/config.txt"
        echo "Detected $DEBIAN_VERSION, using $CNFFILE"
    elif [ -f /boot/config.txt ]; then
        CNFFILE="/boot/config.txt"
        echo "Detected legacy boot path, using $CNFFILE"
    else
        echo "ERROR: Cannot find config.txt — are you running Raspberry Pi OS?"
        exit 1
    fi
}

trim_trailing_blanks() {
    local file="$1"
    awk '
        { lines[NR] = $0 }
        END {
            last = NR
            while (last > 0 && lines[last] ~ /^[[:space:]]*$/) last--
            for (i = 1; i <= last; i++) print lines[i]
        }
    ' "$file" > "${file}.trim" && mv "${file}.trim" "$file"
}

# Remove a named managed block and optionally append a new one under [all].
write_managed_block() {
    local file="$1" name="$2"
    shift 2
    local start="# >>> ${name} (managed by install_Caldera_pi.sh) >>>"
    local end="# <<< ${name} <<<"
    local tmp
    tmp=$(mktemp)

    awk -v s="$start" -v e="$end" '
        $0 == s { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip { print }
    ' "$file" > "$tmp"
    trim_trailing_blanks "$tmp"

    if [ "$#" -gt 0 ]; then
        [ -s "$tmp" ] && printf '\n' >> "$tmp"
        printf '%s\n[all]\n' "$start" >> "$tmp"
        local line
        for line in "$@"; do
            printf '%s\n' "$line" >> "$tmp"
        done
        printf '%s\n' "$end" >> "$tmp"
    fi

    if [ -f "$file" ] && cmp -s "$file" "$tmp"; then
        echo "$name: $file already up to date"
        rm -f "$tmp"
        return 0
    fi

    backup_once "$file"
    cat "$tmp" > "$file"
    rm -f "$tmp"
    echo "Updated $file ($name)"
    return 0
}

# ============================================================
# Initial package list + basic tools
echo ""
echo "--== Updating package lists ==--"
apt-get update > /dev/null 2>&1 || { echo "Failed to update package lists"; exit 1; }

ensure_cmd curl curl || exit 1
ensure_pkg ca-certificates || exit 1

# ============================================================
# Detect system / user
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    USER="$SUDO_USER"
else
    USER=$(logname 2>/dev/null || who | awk 'NR==1{print $1}' || echo "pi")
    [ -n "$USER" ] || USER="pi"
fi

DEBIAN_VERSION=$(grep VERSION_CODENAME /etc/os-release 2>/dev/null | cut -d'=' -f2 | tr -d '"' || echo "unknown")
PI_MODEL=$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || grep "Model" /proc/cpuinfo | cut -d: -f2 | xargs || echo "Unknown")
if echo "$PI_MODEL" | grep -q "Raspberry Pi 5"; then
    IS_PI5=true
else
    IS_PI5=false
fi
OS_LABEL="Raspberry Pi OS ($DEBIAN_VERSION)"

if [ "$DEBIAN_VERSION" != "trixie" ]; then
    echo "WARNING: This script is intended for Raspberry Pi OS Trixie (Debian 13); detected: $DEBIAN_VERSION"
fi

# ============================================================
# Detect config.txt early and make the required first-run backup.
detect_config_path
backup_once "$CNFFILE"

# ============================================================
# Banner
echo ""
echo ""
echo "   ██████╗ █████╗ ██╗     ██████╗ ███████╗██████╗  █████╗"
echo "  ██╔════╝██╔══██╗██║     ██╔══██╗██╔════╝██╔══██╗██╔══██╗"
echo "  ██║     ███████║██║     ██║  ██║█████╗  ██████╔╝███████║"
echo "  ██║     ██╔══██║██║     ██║  ██║██╔══╝  ██╔══██╗██╔══██║"
echo "  ╚██████╗██║  ██║███████╗██████╔╝███████╗██║  ██║██║  ██║"
echo "   ╚═════╝╚═╝  ╚═╝╚══════╝╚═════╝ ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝"
echo ""
echo " Caldera Music Headless installer for Raspberry Pi OS Trixie"
echo ""
echo " Hardware : $PI_MODEL"
echo " OS       : $OS_LABEL"
echo ""

# ============================================================
# Overview of HW and system
echo "--== Overview of HW and system ==--"
ensure_pkg lsb-release || true
grep "Model" /proc/cpuinfo 2>/dev/null || true
uname -a
lsb_release -a 2>/dev/null || cat /etc/os-release

# ============================================================
# User handling
echo ""
echo "--== Verifying current username ==--"
echo "Installation will proceed as user $USER."
echo -n "Do you want to create/change to a different user [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    read -e -p "User to create/use for Caldera (default: $USER): " -i "$USER" NEW_USER
    [ -n "$NEW_USER" ] && USER="$NEW_USER"
fi

if [ ! -d /home/"$USER" ]; then
    echo "--== Creating user $USER ==--"
    ensure_pkg openssl || exit 1
    echo -n "Enter password for user $USER (required): "
    read -r -s PASSWORD
    echo ""
    if [ -z "$PASSWORD" ]; then
        echo "Error: Password cannot be empty"
        exit 1
    fi
    PASSWORDCRYPTED=$(echo "$PASSWORD" | openssl passwd -6 -stdin)
    useradd -m -p "$PASSWORDCRYPTED" -s /bin/bash "$USER" || {
        echo "Failed to create user $USER"
        exit 1
    }
    if [ -d /home/pi ]; then
        echo "--== Disabling default user pi ==--"
        usermod -s /sbin/nologin pi 2>/dev/null || true
        passwd -d pi 2>/dev/null || true
    fi
fi

USER_HOME=$(getent passwd "$USER" | cut -d: -f6)
[ -n "$USER_HOME" ] || USER_HOME="/home/$USER"
USER_UID=$(id -u "$USER")
USER_GID=$(id -g "$USER")

# Add user to necessary groups
echo ""
echo "--== Checking user groups ==--"
GROUPS_ADDED=()
for group in sudo audio video render input plugdev gpio i2c spi dialout; do
    if getent group "$group" >/dev/null 2>&1; then
        if ! id -nG "$USER" 2>/dev/null | grep -qw "$group"; then
            if usermod -aG "$group" "$USER"; then
                GROUPS_ADDED+=("$group")
                echo "Added $USER to $group group"
            fi
        fi
    fi
done
if [ "${#GROUPS_ADDED[@]}" -eq 0 ]; then
    echo "User $USER already has all required groups."
fi

# Configure sudo / NOPASSWD
echo ""
echo "--== Installing and configuring sudo ==--"
ensure_pkg sudo || exit 1
if ! groups "$USER" | grep -qw "sudo"; then
    usermod -aG sudo "$USER"
    echo "Added $USER to sudo group"
else
    echo "User $USER is already in sudo group"
fi
SUDOERS_FILE="/etc/sudoers"
if grep -qE '^%sudo.*NOPASSWD: ALL' "$SUDOERS_FILE" /etc/sudoers.d/* 2>/dev/null; then
    echo "NOPASSWD rule already exists"
else
    SUDOERS_DROPIN="/etc/sudoers.d/010_caldera-nopasswd"
    TMP_SUDOERS=$(mktemp)
    echo "%sudo ALL=(ALL:ALL) NOPASSWD: ALL" > "$TMP_SUDOERS"
    chmod 440 "$TMP_SUDOERS"
    if command -v visudo >/dev/null 2>&1 && ! visudo -cf "$TMP_SUDOERS" >/dev/null 2>&1; then
        echo "WARNING: Could not validate temporary sudoers drop-in; skipping NOPASSWD setup."
        rm -f "$TMP_SUDOERS"
    else
        backup_once "$SUDOERS_DROPIN"
        install -m 440 -o root -g root "$TMP_SUDOERS" "$SUDOERS_DROPIN"
        rm -f "$TMP_SUDOERS"
        echo "Added NOPASSWD rule in $SUDOERS_DROPIN"
    fi
fi

# ============================================================
# Configure OS Settings
echo ""
echo "--== Configure OS Settings ==--"
echo -n "Do you want to configure OS settings (hostname, timezone, OS/hardware info, Wi-Fi, IPv6, vim)? [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then

# ============================================================
# Hostname
echo ""
echo "--== Verifying current hostname ==--"
OLD_HOSTNAME=$(hostname)
HOST="$OLD_HOSTNAME"
echo "Current hostname: $OLD_HOSTNAME"
echo -n "Do you want to change hostname [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    read -e -p "Hostname for your Raspberry Pi (default: $HOST): " -i "$HOST" NEW_HOST
    NEW_HOST=$(echo "$NEW_HOST" | tr -d ' ')
    if [ -n "$NEW_HOST" ] && [ "$NEW_HOST" != "$OLD_HOSTNAME" ]; then
        backup_once /etc/hostname
        backup_once /etc/hosts
        if command -v hostnamectl >/dev/null 2>&1; then
            hostnamectl set-hostname "$NEW_HOST"
        else
            echo "$NEW_HOST" > /etc/hostname
        fi
        OLD_ESC=$(printf '%s' "$OLD_HOSTNAME" | sed 's/[.[\*^$()+?{|]/\\&/g')
        NEW_ESC=$(printf '%s' "$NEW_HOST" | sed 's/[&/\]/\\&/g')
        sed -i "s/$OLD_ESC/$NEW_ESC/g" /etc/hosts
        if ! grep -qE "[[:space:]]$NEW_ESC([[:space:]]|$)" /etc/hosts; then
            echo "127.0.1.1 $NEW_HOST" >> /etc/hosts
        fi
        HOST="$NEW_HOST"
        REBOOT_REQUIRED=true
        echo "Hostname set to $HOST"
        echo " "
        echo "!!!!!!!!!!          !!!!!!!!!!"
        echo "Please reboot after this script to fully apply the new hostname."
        echo "!!!!!!!!!!          !!!!!!!!!!"
    else
        echo "Hostname unchanged: $OLD_HOSTNAME"
    fi
else
    echo "Keeping current hostname: $OLD_HOSTNAME"
fi

# ============================================================
# Timezone configuration
echo ""
echo "--== Timezone configuration ==--"
if command -v timedatectl >/dev/null 2>&1 && timedatectl show >/dev/null 2>&1; then
    current_timezone=$(timedatectl show --property=Timezone --value 2>/dev/null || echo "Unknown")
    echo "Current timezone: $current_timezone"
    echo -n "Do you want to change timezone [y/N]: "
    read -r answer
    answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
    if [ "$answer" = "y" ]; then
        echo "Available major timezone locations:"
        timedatectl list-timezones | cut -d'/' -f1 | sort -u
        read -p "Enter major timezone location (e.g., America, press Enter to keep current): " major_tz
        if [ -n "$major_tz" ]; then
            echo "Available minor locations for $major_tz:"
            timedatectl list-timezones | grep "^$major_tz/" | cut -d'/' -f2 | sort -u
            read -p "Enter minor timezone location (e.g., Chicago): " minor_tz
            if [ -n "$minor_tz" ]; then
                timezone="$major_tz/$minor_tz"
                if timedatectl list-timezones | grep -q "^$timezone$"; then
                    if [ "$timezone" != "$current_timezone" ]; then
                        backup_once /etc/localtime
                        backup_once /etc/timezone
                        timedatectl set-timezone "$timezone"
                        echo "Timezone changed to $timezone"
                    else
                        echo "Timezone already set to $timezone"
                    fi
                else
                    echo "Error: Invalid timezone $timezone"
                fi
            else
                echo "No minor location provided, keeping current timezone"
            fi
        else
            echo "Keeping current timezone"
        fi
    else
        echo "Keeping current timezone: $current_timezone"
    fi
else
    current_timezone=$(cat /etc/timezone 2>/dev/null || echo "Unknown")
    echo "Current timezone: $current_timezone"
    echo -n "Do you want to change timezone [y/N]: "
    read -r answer
    answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
    if [ "$answer" = "y" ]; then
        echo "Available major timezone locations:"
        ls /usr/share/zoneinfo | grep -v '\.' | sort -u
        read -p "Enter major timezone location (press Enter to keep current): " major_tz
        if [ -n "$major_tz" ] && [ -d "/usr/share/zoneinfo/$major_tz" ]; then
            echo "Available minor locations for $major_tz:"
            ls "/usr/share/zoneinfo/$major_tz" | grep -v '\.' | sort -u
            read -p "Enter minor timezone location: " minor_tz
            if [ -n "$minor_tz" ] && [ -f "/usr/share/zoneinfo/$major_tz/$minor_tz" ]; then
                timezone="$major_tz/$minor_tz"
                backup_once /etc/localtime
                backup_once /etc/timezone
                ln -sf "/usr/share/zoneinfo/$timezone" /etc/localtime
                echo "$timezone" > /etc/timezone
                echo "Timezone changed to $timezone"
            else
                echo "Invalid timezone, keeping current"
            fi
        else
            echo "Invalid major timezone, keeping current"
        fi
    else
        echo "Keeping current timezone: $current_timezone"
    fi
fi

# ============================================================
# OS version / hostname display
echo ""
echo "--== OS version ==--"
cat /etc/os-release

echo ""
echo "--== Hostname ==--"
if command -v hostnamectl >/dev/null 2>&1 && hostnamectl status >/dev/null 2>&1; then
    hostnamectl | grep "Static hostname" | awk '{print $3}'
else
    if [ -f /etc/hostname ]; then
        cat /etc/hostname
    else
        hostname
    fi
fi

# ============================================================
# Hardware configuration prompt
echo ""
echo "--== Hardware Configuration ==--"
echo -n "Do you want to list hardware configuration (Partitioning, RAM, WiFi, CPUs)? [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    echo ""
    echo "--== Partitioning ==--"
    lsblk
    echo ""
    echo "--== RAM ==--"
    free -m
    echo ""
    echo "--== CPUs ==--"
    lscpu
else
    echo "Skipping hardware configuration"
fi

# ============================================================
# Wi-Fi rfkill / country configuration (Trixie-aware)
echo ""
echo "--== Wi-Fi configuration ==--"
ensure_cmd rfkill rfkill || exit 1

get_wifi_cc() {
    local cc=""
    if command -v raspi-config >/dev/null 2>&1; then
        cc=$(raspi-config nonint get_wifi_country 2>/dev/null || true)
    fi
    if [ -z "$cc" ] && command -v iw >/dev/null 2>&1; then
        cc=$(iw reg get 2>/dev/null | awk '/^country [A-Z][A-Z]:/{print $2}' | tr -d ':' | head -1)
    fi
    if [ -z "$cc" ] && [ -f /etc/wpa_supplicant/wpa_supplicant.conf ]; then
        cc=$(grep -m1 '^country=' /etc/wpa_supplicant/wpa_supplicant.conf | cut -d'=' -f2 | tr -d ' ' || true)
    fi
    case "$cc" in
        ""|00|"not set") cc="" ;;
    esac
    echo "$cc"
}

set_wifi_cc() {
    local cc="$1"
    [ -n "$cc" ] || return 1
    if command -v raspi-config >/dev/null 2>&1; then
        backup_once /etc/wpa_supplicant/wpa_supplicant.conf
        raspi-config nonint do_wifi_country "$cc" || return 1
        command -v iw >/dev/null 2>&1 && iw reg set "$cc" 2>/dev/null || true
    elif [ -f /etc/wpa_supplicant/wpa_supplicant.conf ]; then
        backup_once /etc/wpa_supplicant/wpa_supplicant.conf
        sed -i '/^country=/d' /etc/wpa_supplicant/wpa_supplicant.conf
        echo "country=$cc" >> /etc/wpa_supplicant/wpa_supplicant.conf
        command -v wpa_cli >/dev/null 2>&1 && wpa_cli -i wlan0 reconfigure 2>/dev/null || true
    else
        # Fallback for a minimal system without raspi-config.
        backup_once /etc/default/crda
        mkdir -p /etc/default
        echo "REGDOMAIN=$cc" > /etc/default/crda
        command -v iw >/dev/null 2>&1 && iw reg set "$cc" 2>/dev/null || true
    fi
    return 0
}

echo ""
echo "--== Current Wi-Fi status ==--"
rfkill list wifi 2>/dev/null || true

CURRENT_CC=$(get_wifi_cc)
if [ -z "$CURRENT_CC" ]; then
    CURRENT_CC="not set"
fi
echo "Current Wi-Fi country code: $CURRENT_CC"

current_timezone=$(timedatectl show --property=Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo "Unknown")
ZONETAB=/usr/share/zoneinfo/zone.tab
SUGGESTED_CC=$(awk -v tz="$current_timezone" '$3 == tz {print $1}' "$ZONETAB" 2>/dev/null | head -1 || true)
if [ -n "$SUGGESTED_CC" ] && [ "$SUGGESTED_CC" != "$CURRENT_CC" ]; then
    echo "Suggested country code based on timezone ($current_timezone): $SUGGESTED_CC"
fi

if rfkill list wifi 2>/dev/null | grep -q "Soft blocked: yes"; then
    echo ""
    echo "Wi-Fi is currently soft-blocked by rfkill."
    echo -n "Do you want to remove the Wi-Fi rfkill block? [y/N]: "
    read -r answer
    answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
    if [ "$answer" = "y" ]; then
        if [ -n "$SUGGESTED_CC" ]; then
            set_wifi_cc "$SUGGESTED_CC" || true
        elif [ "$CURRENT_CC" != "not set" ] && [ -n "$CURRENT_CC" ]; then
            set_wifi_cc "$CURRENT_CC" || true
        fi
        rfkill unblock wifi
        echo "Wi-Fi unblocked with country code: ${SUGGESTED_CC:-$CURRENT_CC}"
    fi
else
    echo "Wi-Fi is not blocked."
fi

echo ""
echo -n "Do you want to change the Wi-Fi country code (currently: $CURRENT_CC)? [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    echo ""
    echo "Available country codes (2-letter ISO 3166-1)."
    echo "Common examples: US, GB, DE, FR, CA, AU, NL, SE, DK, NO, FI"
    if [ -n "$SUGGESTED_CC" ]; then
        echo "Suggested based on your timezone: $SUGGESTED_CC"
        read -e -p "Enter country code: " -i "$SUGGESTED_CC" NEW_CC
    else
        read -e -p "Enter country code: " NEW_CC
    fi
    NEW_CC=$(echo "$NEW_CC" | tr '[:lower:]' '[:upper:]' | tr -d ' ')
    if [[ "$NEW_CC" =~ ^[A-Z]{2}$ ]]; then
        if set_wifi_cc "$NEW_CC"; then
            echo "Wi-Fi country code set to: $NEW_CC"
        else
            echo "WARNING: Failed to set Wi-Fi country code to $NEW_CC"
        fi
    else
        echo "Invalid country code '$NEW_CC', keeping current: $CURRENT_CC"
    fi
fi

# ============================================================
# IPv6 configuration
echo ""
echo "--== IPv6 configuration ==--"
echo -n "Do you want to disable IPv6 [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    echo ""
    echo "--== Disabling IPv6 ==--"
    IPV6_CONF="/etc/sysctl.d/disable-ipv6.conf"
    if [ ! -f "$IPV6_CONF" ]; then
        cat > "$IPV6_CONF" <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF
        sysctl -p "$IPV6_CONF" >/dev/null 2>&1 || true
        echo "IPv6 disabled"
    else
        echo "IPv6 already disabled"
    fi
fi

# ============================================================
# vim configuration
echo ""
echo "--== Installing and configuring vim ==--"
echo -n "Do you want to install and set vim as default editor [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    ensure_pkg vim || true
    if ! update-alternatives --get-selections 2>/dev/null | grep -q "editor.*vim.basic"; then
        backup_once /etc/alternatives/editor
        update-alternatives --set editor /usr/bin/vim.basic
        echo "Set vim as default editor"
    else
        echo "vim is already set as default editor"
    fi
fi

else
    echo "Skipping OS settings"
fi

# ============================================================
# Sound output configuration
overlay_description() {
    case "$1" in
        hifiberry-dac) echo "HiFiBerry DAC / DAC+ Light / DAC Zero / MiniAmp / BeoCreate / DAC+ RTC" ;;
        hifiberry-dacplus-std) echo "HiFiBerry DAC+ Standard / Amp2 / Amp4" ;;
        hifiberry-dacplus-pro) echo "HiFiBerry DAC+ Pro / DAC2 Pro / DAC2 Pro XLR" ;;
        hifiberry-dacplushd) echo "HiFiBerry DAC2 HD" ;;
        hifiberry-dacplusadc) echo "HiFiBerry DAC+ ADC" ;;
        hifiberry-dacplusadcpro) echo "HiFiBerry DAC+ ADC PRO / DAC2 ADC Pro" ;;
        hifiberry-dacplusdsp) echo "HiFiBerry DAC+ DSP" ;;
        hifiberry-dac8x) echo "HiFiBerry DAC8x / Studio DAC8x" ;;
        hifiberry-studio-dac8x-pro) echo "HiFiBerry Studio DAC8x PRO" ;;
        hifiberry-digi) echo "HiFiBerry Digi / Digi+ / Digi2 Standard" ;;
        hifiberry-digi-pro) echo "HiFiBerry Digi+ Pro / Digi2 Pro" ;;
        hifiberry-studio-digi) echo "HiFiBerry Studio Digi I/O / AES" ;;
        hifiberry-amp) echo "HiFiBerry Amp / Amp+" ;;
        hifiberry-amp3) echo "HiFiBerry Amp3" ;;
        hifiberry-amp4pro) echo "HiFiBerry Amp4 Pro" ;;
        hifiberry-amp100) echo "HiFiBerry Amp100" ;;
        allo-piano-dac-pcm512x-audio) echo "Allo Piano" ;;
        allo-piano-dac-plus-pcm512x-audio) echo "Allo Piano 2.1" ;;
        allo-boss-dac-pcm512x-audio) echo "Allo Boss / Mini Boss / InnoMaker DAC HAT / DAC Mini" ;;
        allo-digione) echo "Allo DigiOne / DigiOne Signature / InnoMaker Digi One" ;;
        allo-boss2-dac-audio) echo "Allo Boss2" ;;
        allo-katana-dac-audio) echo "Allo Katana / InnoMaker HiFi DAC PRO" ;;
        justboom-dac) echo "JustBoom DAC/Amp HAT or Zero" ;;
        justboom-digi) echo "JustBoom Digi HAT or Zero" ;;
        justboom-both) echo "JustBoom DAC + Digi combined" ;;
        i-sabre-q2m) echo "Audiophonics I-SABRE Q2M" ;;
        merus-amp) echo "InnoMaker HiFi AMP PRO / Merus Amp" ;;
        *) echo "$1" ;;
    esac
}

detect_hat() {
    echo ""
    echo "--== Attempting automatic HAT detection ==--"
    local found_something=false

    # 1. HAT EEPROM exposed by the firmware in the device tree.
    if [ -r /proc/device-tree/hat/product ]; then
        local hat_product hat_vendor
        hat_product=$(tr -d '\0' < /proc/device-tree/hat/product 2>/dev/null || true)
        hat_vendor=$(tr -d '\0' < /proc/device-tree/hat/vendor 2>/dev/null || true)
        if [ -n "$hat_product" ]; then
            echo "HAT EEPROM: ${hat_vendor:+$hat_vendor }$hat_product"
            found_something=true
        fi
    fi

    # 2. Existing audio overlay in config.txt (most reliable on a configured system).
    if [ -n "${CNFFILE:-}" ] && [ -f "$CNFFILE" ]; then
        local ov
        while IFS= read -r ov; do
            [ -n "$ov" ] || continue
            echo "Configured overlay: dtoverlay=$ov ($(overlay_description "$ov"))"
            found_something=true
        done < <(grep -E '^[[:space:]]*dtoverlay=(hifiberry-|allo-|justboom-|i-sabre-|merus-amp)' "$CNFFILE" 2>/dev/null \
                 | sed 's/^[[:space:]]*dtoverlay=//; s/[[:space:],].*//' | sort -u)
    fi

    # 3. Currently active ALSA card (helpful when the driver is already loaded).
    if command -v aplay >/dev/null 2>&1; then
        local active_card usb_card
        active_card=$(aplay -l 2>/dev/null | grep '^card ' | grep -viE 'bcm2835|vc4hdmi' | head -1 || true)
        if [ -n "$active_card" ]; then
            echo "Active ALSA card: $active_card"
            found_something=true
        fi
        usb_card=$(aplay -l 2>/dev/null | grep '^card ' | grep -i usb | head -1 || true)
        if [ -n "$usb_card" ]; then
            echo "USB audio device detected: $usb_card"
            echo "           -> select 'USB Audio Dongle' in the sound output menu."
            found_something=true
        fi
    fi

    # 4. I2C probing using the actual chip/register signatures rather than bare
    # address heuristics. The old "grep 60" also matched i2cdetect's "60:" row
    # label, which caused false DAC2 HD detections.
    if ! command -v i2cget >/dev/null 2>&1 || ! command -v i2cdetect >/dev/null 2>&1; then
        apt-get install -y i2c-tools >/dev/null 2>&1 || true
    fi
    modprobe i2c-dev 2>/dev/null || true

    if [ ! -e /dev/i2c-1 ]; then
        echo "I2C bus /dev/i2c-1 not available; skipping I2C probing."
    elif ! command -v i2cget >/dev/null 2>&1; then
        echo "i2cget is unavailable; skipping I2C probing."
    else
        i2c_probe_reg() {
            local addr="$1" reg="$2" val
            val=$(i2cget -y 1 "$addr" "$reg" 2>/dev/null) \
                || val=$(i2cget -y -f 1 "$addr" "$reg" 2>/dev/null) \
                || return 1
            printf '%s' "$val" | tr 'A-F' 'a-f'
        }

        local val
        # HiFiBerry Digi / Digi+ / Digi2 (WM8804 at 0x3b, reg 1 == 0x88)
        val=$(i2c_probe_reg 0x3b 1 || true)
        if [ "$val" = "0x88" ]; then
            echo "I2C probe: WM8804 S/PDIF card at 0x3b (HiFiBerry Digi family / InnoMaker Digi One)"
            echo "           HiFiBerry Digi / Digi+ / Digi2 Standard -> dtoverlay=hifiberry-digi"
            echo "           HiFiBerry Digi+ Pro / Digi2 Pro -> dtoverlay=hifiberry-digi-pro"
            echo "           InnoMaker Digi One -> dtoverlay=allo-digione"
            found_something=true
        fi

        # PCM512x-family DACs (HiFiBerry DAC+, Allo Boss, InnoMaker DAC HAT)
        val=$(i2c_probe_reg 0x4d 40 || true)
        if [ "$val" = "0x02" ]; then
            echo "I2C probe: PCM512x-class DAC at 0x4d (HiFiBerry DAC+ family / Allo Boss / InnoMaker DAC HAT or Mini)"
            found_something=true
        fi

        # HiFiBerry Amp / Amp+
        val=$(i2c_probe_reg 0x1b 0 || true)
        if [ "$val" = "0x6c" ] || [ "$val" = "0x60" ]; then
            echo "I2C probe: HiFiBerry Amp / Amp+ at 0x1b"
            found_something=true
        fi

        # HiFiBerry DAC+ ADC Pro / DAC2 ADC Pro
        val=$(i2c_probe_reg 0x4a 25 || true)
        if [ "$val" = "0x07" ]; then
            echo "I2C probe: HiFiBerry DAC+ ADC Pro / DAC2 ADC Pro at 0x4a"
            found_something=true
        fi

        # HiFiBerry DAC2 HD (PLL at 0x62, reg 17 == 0x8c; DAC at 0x4c)
        val=$(i2c_probe_reg 0x62 17 || true)
        if [ "$val" = "0x8c" ]; then
            echo "I2C probe: HiFiBerry DAC2 HD (PLL at 0x62)"
            found_something=true
        fi

        # HiFiBerry BeoCreate (clock generator at 0x60, reg 2 == 0x03)
        val=$(i2c_probe_reg 0x60 2 || true)
        if [ "$val" = "0x03" ]; then
            echo "I2C probe: HiFiBerry BeoCreate at 0x60"
            found_something=true
        fi
    fi

    if [ "$found_something" = false ]; then
        echo "No HAT identified from EEPROM, config.txt, ALSA, or I2C."
        echo "(USB audio devices won't appear here; a Digi/SPDIF card without an EEPROM is identified once its overlay is configured.)"
    fi
}

apply_audio_config() {
    local mode="$1" overlay="${2:-}"
    local f="$CNFFILE"
    AUDIO_CONFIG_PERFORMED=true
    if [ ! -f "$f" ]; then
        mkdir -p "$(dirname "$f")"
        touch "$f"
        chmod 644 "$f"
        echo "Created $f"
    fi

    local tmp
    tmp=$(mktemp)
    awk -v s="# >>> caldera-audio (managed by install_Caldera_pi.sh) >>>" \
            -v e="# <<< caldera-audio <<<" '
        $0 == s { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip { print }
    ' "$f" > "$tmp"
    sed -i -E '/^[[:space:]]*(dtparam=audio=|dtoverlay=(hifiberry|allo|justboom|i-sabre|merus-amp)|dtoverlay=vc4-(fkms|kms)-v3d|hdmi_force_hotplug=|hdmi_drive=|hdmi_force_edid_audio=)/d' "$tmp"
    trim_trailing_blanks "$tmp"

    local lines=()
    lines+=("dtparam=audio=off")
    if [ "$mode" = "hdmi" ]; then
        lines+=("dtoverlay=vc4-kms-v3d")
        lines+=("hdmi_force_hotplug=1")
        lines+=("hdmi_drive=2")
        lines+=("hdmi_force_edid_audio=1")
    else
        lines+=("dtoverlay=vc4-kms-v3d,noaudio")
        if [ -n "$overlay" ]; then
            lines+=("$overlay")
        fi
    fi

    [ -s "$tmp" ] && printf '\n' >> "$tmp"
    printf '# >>> caldera-audio (managed by install_Caldera_pi.sh) >>>\n[all]\n' >> "$tmp"
    local line
    for line in "${lines[@]}"; do
        printf '%s\n' "$line" >> "$tmp"
    done
    printf '# <<< caldera-audio <<<\n' >> "$tmp"

    if cmp -s "$f" "$tmp"; then
        echo "Audio config in $f already up to date"
        rm -f "$tmp"
    else
        backup_once "$f"
        cat "$tmp" > "$f"
        rm -f "$tmp"
        echo "Updated $f for audio configuration"
        REBOOT_REQUIRED=true
    fi

    if [ "$mode" = "hat" ] && [ -n "$overlay" ]; then
        echo "Configured: $overlay"
    elif [ "$mode" = "usb" ]; then
        echo "Configured: USB Audio"
    elif [ "$mode" = "hdmi" ]; then
        echo "Configured: HDMI Audio"
    fi
    if [ "$IS_PI5" = true ]; then
        echo "Pi 5 detected: onboard audio disabled with dtparam=audio=off."
    fi
    return 0
}

remove_asound_conf() {
    if [ -f /etc/asound.conf ]; then
        backup_once /etc/asound.conf
        rm -f /etc/asound.conf
        echo "Removed /etc/asound.conf (not needed for this audio configuration)"
    fi
}

write_usb_asound_conf() {
    local card="$1"
    local tmp
    tmp=$(mktemp)
    cat > "$tmp" <<EOF
# Caldera Music USB Audio configuration
# Managed by install_Caldera_pi.sh
# Uses the ALSA card name/ID for stability across reboots.
# If audio stops working after a reboot, re-run the installer sound section.

pcm.!default {
    type hw
    card $card
    device 0
}

ctl.!default {
    type hw
    card $card
}
EOF
    if [ -f /etc/asound.conf ] && cmp -s /etc/asound.conf "$tmp"; then
        echo "/etc/asound.conf already up to date"
        rm -f "$tmp"
        return 0
    fi
    backup_once /etc/asound.conf
    install -m 644 "$tmp" /etc/asound.conf
    rm -f "$tmp"
    echo "Created/updated /etc/asound.conf using card: $card"
}

verify_audio() {
    echo ""
    echo "--== Verifying audio configuration ==--"
    if command -v aplay >/dev/null 2>&1; then
        echo "Currently detected audio cards:"
        aplay -l 2>/dev/null || echo "No cards detected."
        echo ""
        echo "NOTE: HAT cards often do not appear until after a reboot."
        echo "If your HAT is missing from the list above, reboot and check with: aplay -l"
    fi
}

report_hardware_mixers() {
    if ! command -v amixer >/dev/null 2>&1 || ! command -v aplay >/dev/null 2>&1; then
        echo "        alsa-utils/amixer or aplay is not installed; cannot check for a hardware mixer."
        echo "        If the DAC has a hardware mixer, set it to 0 dB in alsamixer and save:"
        echo "          sudo alsactl store"
        return 0
    fi

    local -a cards=()
    local line card
    while IFS= read -r line; do
        card=$(printf '%s\n' "$line" | sed -n 's/^card [0-9]*: \([^[:space:]]*\).*/\1/p')
        [ -n "$card" ] && cards+=("$card")
    done < <(aplay -l 2>/dev/null | grep '^card ' | grep -viE 'bcm2835|vc4hdmi')

    if [ "${#cards[@]}" -eq 0 ]; then
        echo "        No active non-onboard playback card detected right now."
        echo "        After reboot/connecting the DAC, verify with: aplay -l"
        echo "        If the DAC has a hardware mixer, set it to 0 dB in alsamixer and save:"
        echo "          sudo alsactl store"
        return 0
    fi

    local found_mixer=false
    local need_attention=false
    for card in "${cards[@]}"; do
        local -a controls=()
        local ctl out
        while IFS= read -r ctl; do
            [ -n "$ctl" ] && controls+=("$ctl")
        done < <(amixer -c "$card" scontrols 2>/dev/null | sed -n "s/^Simple mixer control '\([^']*\)',[0-9][0-9]*\$/\1/p")

        local -a volume_controls=()
        for ctl in "${controls[@]}"; do
            out=$(amixer -c "$card" sget "$ctl" 2>/dev/null || true)
            if printf '%s\n' "$out" | grep -qE ': Playback .*(\[[0-9]+%\]|\[[+-]?[0-9.]+dB\])'; then
                volume_controls+=("$ctl")
            fi
        done

        if [ "${#volume_controls[@]}" -eq 0 ]; then
            echo "        Card $card: no hardware playback volume mixer found — no 0 dB mixer setup needed."
            continue
        fi

        found_mixer=true
        echo "        Card $card: hardware playback mixer detected."
        for ctl in "${volume_controls[@]}"; do
            out=$(amixer -c "$card" sget "$ctl" 2>/dev/null || true)
            local pb_lines
            pb_lines=$(printf '%s\n' "$out" | grep -E ': Playback .*(\[[0-9]+%\]|\[[+-]?[0-9.]+dB\])')
            echo "          $ctl:"
            printf '%s\n' "$pb_lines" | sed 's/^/            /'
            if printf '%s\n' "$pb_lines" | grep -qE '\[off\]'; then
                need_attention=true
            fi
            if printf '%s\n' "$pb_lines" | grep -qE '\[[+-]?[0-9.]+dB\]'; then
                if printf '%s\n' "$pb_lines" | grep -vqE '\[0(\.0+)?dB\]'; then
                    need_attention=true
                fi
            else
                if printf '%s\n' "$pb_lines" | grep -vq '\[100%\]'; then
                    need_attention=true
                fi
            fi
        done
    done

    if [ "$found_mixer" = true ]; then
        if [ "$need_attention" = true ]; then
            echo "        WARNING: At least one hardware playback control is not at 0 dB / 100%."
            echo "        Set playback controls to 0 dB (100%) in alsamixer for bit-perfect output."
        else
            echo "        Hardware playback controls appear to be at 0 dB / 100%."
        fi
        if [ -f /var/lib/alsa/asound.state ]; then
            echo "        Saved ALSA mixer state exists: /var/lib/alsa/asound.state"
            echo "        If you adjust the mixer, persist it with: sudo alsactl store"
        else
            echo "        No saved ALSA mixer state found."
            echo "        Save the 0 dB mixer state with: sudo alsactl store"
        fi
    else
        echo "        No hardware playback volume mixer found — 0 dB mixer setup is not needed."
    fi
    return 0
}

echo ""
echo "--== Sound output configuration ==--"
echo -n "Do you want to configure sound output (HiFiBerry, Allo/InnoMaker, JustBoom, Audiophonics, HDMI, or USB Audio Dongle)? [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    echo ""
    echo "--== Installing alsa-utils ==--"
    ensure_pkg alsa-utils || exit 1

    echo ""
    echo "--== Analog and digital audio devices ==--"
    cat /proc/asound/cards 2>/dev/null || true
    echo ""
    echo "--== PCMs defined ==--"
    aplay -L 2>/dev/null || true

    detect_hat

    echo ""
    echo "--== Select audio configuration ==--"
    title="Select audio option:"
    prompt="Pick your option:"
    options=("HiFiBerry HAT" "Allo / InnoMaker HAT" "JustBoom HAT" "Audiophonics HAT" "HDMI Audio" "USB Audio Dongle")
    echo "$title"
    PS3="$prompt "
    select opt in "${options[@]}" "Quit"; do
        case "$REPLY" in
        1)
            echo ""
            echo "--== Configuring HiFiBerry HAT ==--"
            hifi_options=(
                "DAC / DAC+ Light / DAC Zero / MiniAmp / BeoCreate / DAC+ RTC"
                "DAC+ Standard / Amp2 / Amp4 (kernel >= 6.1.77)"
                "DAC+ Pro / DAC2 Pro / DAC2 Pro XLR (kernel >= 6.1.77)"
                "DAC2 HD"
                "DAC+ ADC"
                "DAC+ ADC PRO / DAC2 ADC Pro"
                "DAC+ DSP"
                "DAC8x / Studio DAC8x (Pi 5 only)"
                "Studio DAC8x PRO (Pi 5 only)"
                "Digi / Digi+ / Digi2 Standard"
                "Digi+ Pro / Digi2 Pro"
                "Studio Digi I/O / AES"
                "Amp / Amp+"
                "Amp3"
                "Amp4 Pro"
                "Amp100"
            )
            PS3="Pick your HiFiBerry card: "
            select hifi_opt in "${hifi_options[@]}" "Quit"; do
                case "$REPLY" in
                1) overlay="dtoverlay=hifiberry-dac";                 echo "Selected: $hifi_opt";;
                2) overlay="dtoverlay=hifiberry-dacplus-std";         echo "Selected: $hifi_opt";;
                3) overlay="dtoverlay=hifiberry-dacplus-pro";         echo "Selected: $hifi_opt";;
                4) overlay="dtoverlay=hifiberry-dacplushd";           echo "Selected: $hifi_opt";;
                5) overlay="dtoverlay=hifiberry-dacplusadc";          echo "Selected: $hifi_opt";;
                6) overlay="dtoverlay=hifiberry-dacplusadcpro";       echo "Selected: $hifi_opt";;
                7) overlay="dtoverlay=hifiberry-dacplusdsp";          echo "Selected: $hifi_opt";;
                8) overlay="dtoverlay=hifiberry-dac8x";               echo "Selected: $hifi_opt";;
                9) overlay="dtoverlay=hifiberry-studio-dac8x-pro";    echo "Selected: $hifi_opt";;
                10) overlay="dtoverlay=hifiberry-digi";               echo "Selected: $hifi_opt";;
                11) overlay="dtoverlay=hifiberry-digi-pro";           echo "Selected: $hifi_opt";;
                12) overlay="dtoverlay=hifiberry-studio-digi";        echo "Selected: $hifi_opt";;
                13) overlay="dtoverlay=hifiberry-amp";                echo "Selected: $hifi_opt";;
                14) overlay="dtoverlay=hifiberry-amp3";               echo "Selected: $hifi_opt";;
                15) overlay="dtoverlay=hifiberry-amp4pro";            echo "Selected: $hifi_opt";;
                16) overlay="dtoverlay=hifiberry-amp100";             echo "Selected: $hifi_opt";;
                17) overlay=""; echo "Continuing without HiFiBerry selection"; break;;
                *) echo "Invalid option"; continue;;
                esac
                break
            done
            if [ -n "${overlay:-}" ]; then
                apply_audio_config "hat" "$overlay"
                remove_asound_conf
            fi
            break
            ;;
        2)
            echo ""
            echo "--== Configuring Allo / InnoMaker HAT ==--"
            allo_options=(
                "Allo Piano HIFI DAC (PCM5122)"
                "Allo Piano 2.1 HIFI DAC (PCM5142)"
                "Allo Boss / Mini Boss / InnoMaker HiFi DAC HAT / HiFi DAC Mini (PCM5122)"
                "Allo DigiOne / DigiOne Signature / InnoMaker Digi One (S/PDIF)"
                "Allo Boss2 Player (CS43198)"
                "Allo Katana DAC / InnoMaker HiFi DAC PRO (ES9038Q2M)"
                "InnoMaker HiFi AMP HAT (TAS5713, 25W)"
                "InnoMaker HiFi AMP PRO / AMP PRO MINI (MA12070P)"
            )
            PS3="Pick your Allo / InnoMaker card: "
            select allo_opt in "${allo_options[@]}" "Quit"; do
                case "$REPLY" in
                1) overlay="dtoverlay=allo-piano-dac-pcm512x-audio";      echo "Selected: $allo_opt";;
                2) overlay="dtoverlay=allo-piano-dac-plus-pcm512x-audio"; echo "Selected: $allo_opt";;
                3) overlay="dtoverlay=allo-boss-dac-pcm512x-audio";       echo "Selected: $allo_opt";;
                4) overlay="dtoverlay=allo-digione";                       echo "Selected: $allo_opt";;
                5) overlay="dtoverlay=allo-boss2-dac-audio";              echo "Selected: $allo_opt";;
                6) overlay="dtoverlay=allo-katana-dac-audio";             echo "Selected: $allo_opt";;
                7) overlay="dtoverlay=hifiberry-amp";                     echo "Selected: $allo_opt";;
                8) overlay="dtoverlay=merus-amp";                         echo "Selected: $allo_opt";;
                9) overlay=""; echo "Continuing"; break;;
                *) echo "Invalid option"; continue;;
                esac
                break
            done
            if [ -n "${overlay:-}" ]; then
                apply_audio_config "hat" "$overlay"
                remove_asound_conf
            fi
            break
            ;;
        3)
            echo ""
            echo "--== Configuring JustBoom HAT ==--"
            justboom_options=(
                "DAC HAT / DAC Zero / Amp HAT / Amp Zero"
                "Digi HAT / Digi Zero"
                "DAC + Digi combined (justboom-both)"
            )
            PS3="Pick your JustBoom card: "
            select justboom_opt in "${justboom_options[@]}" "Quit"; do
                case "$REPLY" in
                1) overlay="dtoverlay=justboom-dac";  echo "Selected: $justboom_opt";;
                2) overlay="dtoverlay=justboom-digi"; echo "Selected: $justboom_opt";;
                3) overlay="dtoverlay=justboom-both"; echo "Selected: $justboom_opt";;
                4) overlay=""; echo "Continuing"; break;;
                *) echo "Invalid option"; continue;;
                esac
                break
            done
            if [ -n "${overlay:-}" ]; then
                apply_audio_config "hat" "$overlay"
                remove_asound_conf
            fi
            break
            ;;
        4)
            echo ""
            echo "--== Configuring Audiophonics HAT ==--"
            audio_options=(
                "I-SABRE Q2M DAC (ES9028Q2M / ES9038Q2M / Kali Edition / EVO-SABRE)"
            )
            PS3="Pick your Audiophonics card: "
            select audio_opt in "${audio_options[@]}" "Quit"; do
                case "$REPLY" in
                1) overlay="dtoverlay=i-sabre-q2m"; echo "Selected: $audio_opt";;
                2) overlay=""; echo "Continuing"; break;;
                *) echo "Invalid option"; continue;;
                esac
                break
            done
            if [ -n "${overlay:-}" ]; then
                apply_audio_config "hat" "$overlay"
                remove_asound_conf
            fi
            break
            ;;
        5)
            echo ""
            echo "--== Configuring HDMI audio ==--"
            apply_audio_config "hdmi"
            remove_asound_conf
            break
            ;;
        6)
            echo ""
            echo "--== Configuring USB Audio Dongle ==--"
            apply_audio_config "usb"

            echo ""
            echo "--== Detected USB audio devices ==--"
            USB_LINE=$(aplay -l 2>/dev/null | grep -i "usb" | head -1 || true)
            USB_CARD_NAME=""
            USB_CARD_NUM=""
            if [ -z "$USB_LINE" ]; then
                echo "WARNING: No USB audio device detected right now."
                echo "Plug it in before running this section for best results."
                echo "Proceeding with fallback card index 0 (onboard/HDMI audio will be disabled)."
                USB_CARD_NAME="0"
            else
                echo "$USB_LINE"
                USB_CARD_NAME=$(printf '%s\n' "$USB_LINE" | sed -n 's/^card [0-9]*: \([^[:space:]]*\).*/\1/p')
                USB_CARD_NUM=$(printf '%s\n' "$USB_LINE" | awk '{print $2}' | tr -d ':' || true)
                if [ -n "$USB_CARD_NAME" ]; then
                    echo "Using card: $USB_CARD_NAME (card ${USB_CARD_NUM:-unknown})"
                else
                    echo "WARNING: Could not parse USB card name; using fallback card index 0."
                    USB_CARD_NAME="0"
                fi
            fi
            write_usb_asound_conf "$USB_CARD_NAME"
            break
            ;;
        7)
            echo "Skipping audio configuration"
            break
            ;;
        *) echo "Invalid option"; continue;;
        esac
    done

    verify_audio
else
    echo "Skipping sound output configuration"
fi

# ============================================================
# Possible Audio enhancements
echo ""
echo "--== Possible Audio Enhancement Tricks ==--"
echo "     The Raspberry Pi 5 can be noisier than older versions of the Raspberry Pi"
echo "     due to these Raspberry Pi 5 introductions:"
echo "     - Faster CPU"
echo "     - PCIe controller"
echo "     - Higher switching currents"
echo "     - More aggressive power management"
echo ""
echo "     These factors create more broadband RF noise inside the board compared to earlier versions."
echo ""
echo "     NOTE: These enhancements are most effective for HAT DAC and USB audio users."
echo "           HDMI audio is a fully digital signal and is inherently immune to power rail"
echo "           and RF noise — these tweaks will have no audible effect for HDMI audio users."
echo ""
echo -n "Do you want to set or remove additional audio enhancements? [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    AUDIO_TYPE="unknown"
    if [ -n "${CNFFILE:-}" ] && [ -f "$CNFFILE" ]; then
        if grep -q "hdmi_force_hotplug" "$CNFFILE" 2>/dev/null; then
            AUDIO_TYPE="hdmi"
        elif grep -qE "dtoverlay=(hifiberry|allo|justboom|i-sabre|merus-amp)" "$CNFFILE" 2>/dev/null; then
            AUDIO_TYPE="hat"
        elif [ -f /etc/asound.conf ] && grep -q "USB" /etc/asound.conf 2>/dev/null; then
            AUDIO_TYPE="usb"
        fi
    fi

    if [ "$AUDIO_TYPE" = "hdmi" ]; then
        echo ""
        echo "      Detected HDMI audio configuration."
        echo "      HDMI transmits audio as a fully digital signal — it is inherently immune"
        echo "      to power rail switching noise and RF interference from WiFi/Bluetooth."
        echo "      The enhancements below will have no audible effect for HDMI audio."
        echo "      Continuing anyway in case your setup has changed since audio was configured."
        echo ""
    fi

    # WiFi and Bluetooth
    echo ""
    echo "      Disabling WiFi and Bluetooth removes RF interference from the 2.4GHz radio"
    echo "      which shares a chip on the Pi and can bleed into the I2S bus and power rails"
    echo "      used by HAT DACs and USB audio devices."
    if [ "$AUDIO_TYPE" = "hdmi" ]; then
        echo "      For HDMI audio this is unlikely to have any audible effect."
    fi
    echo "      Only recommended if your Pi is on wired ethernet."
    echo "      WARNING: Disabling WiFi removes the Pi's Wi-Fi interface. If this Pi"
    echo "               connects over Wi-Fi (not Ethernet), it will disconnect it and"
    echo "               break AirPlay/remote control. AirPlay still works over Ethernet."
    if ip route show default 2>/dev/null | grep -q ' dev wl'; then
        echo "      WARNING: Your current default route is over Wi-Fi. Disabling WiFi will"
        echo "               disconnect this Pi from the network (and break AirPlay)."
    fi
    echo ""

    set_wifi_bt_disabled() {
        local disable="$1" f="$CNFFILE"
        local wifi_overlay="dtoverlay=disable-wifi"
        local bt_overlay="dtoverlay=disable-bt"
        if [ "$IS_PI5" = true ]; then
            wifi_overlay="dtoverlay=disable-wifi-pi5"
            bt_overlay="dtoverlay=disable-bt-pi5"
        fi
        local tmp
        tmp=$(mktemp)
        awk -v s="# >>> caldera-enhancements (managed by install_Caldera_pi.sh) >>>" \
                -v e="# <<< caldera-enhancements <<<" '
            $0 == s { skip = 1; next }
            $0 == e { skip = 0; next }
            !skip { print }
        ' "$f" > "$tmp"
        sed -i -E '/^[[:space:]]*dtoverlay=disable-(wifi|bt)(-pi5)?[[:space:]]*$/d' "$tmp"
        trim_trailing_blanks "$tmp"
        if [ "$disable" = "yes" ]; then
            [ -s "$tmp" ] && printf '\n' >> "$tmp"
            printf '# >>> caldera-enhancements (managed by install_Caldera_pi.sh) >>>\n[all]\n%s\n%s\n# <<< caldera-enhancements <<<\n' "$wifi_overlay" "$bt_overlay" >> "$tmp"
        fi
        if cmp -s "$f" "$tmp"; then
            echo "config.txt WiFi/Bluetooth settings already up to date"
            rm -f "$tmp"
        else
            backup_once "$f"
            cat "$tmp" > "$f"
            rm -f "$tmp"
            REBOOT_REQUIRED=true
            if [ "$disable" = "yes" ]; then
                echo "WiFi and Bluetooth disabled with $wifi_overlay / $bt_overlay. Reboot to activate."
            else
                echo "WiFi and Bluetooth re-enabled. Reboot to activate."
            fi
        fi
    }

    WIFI_BT_DISABLED=false
    if grep -qE '^[[:space:]]*dtoverlay=disable-(wifi|bt)(-pi5)?[[:space:]]*$' "$CNFFILE" 2>/dev/null; then
        WIFI_BT_DISABLED=true
    fi

    if [ "$WIFI_BT_DISABLED" = false ]; then
        echo -n "Do you want to disable WiFi and Bluetooth to remove possible switching noise? [y/N]: "
        read -r answer
        answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
        if [ "$answer" = "y" ]; then
            set_wifi_bt_disabled "yes"
            echo ""
        fi
    else
        echo "WiFi and Bluetooth are currently disabled."
        echo -n "Do you want to re-enable WiFi and Bluetooth? [y/N]: "
        read -r answer
        answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
        if [ "$answer" = "y" ]; then
            set_wifi_bt_disabled "no"
            echo ""
        fi
    fi

    # CPU frequency governor.
    # Raspberry Pi OS Trixie sets the default ondemand governor with udev:
    # /usr/lib/udev/rules.d/60-ondemand-governor.rules.  Override that exact
    # filename in /etc/udev/rules.d so the setting survives boot and udev
    # CPU events.  (cpufrequtils was removed from Debian Trixie.)
    CPU_UDEV_RULE="/etc/udev/rules.d/60-ondemand-governor.rules"
    echo ""
    echo "      Setting the CPU governor to powersave locks the CPU to its minimum frequency,"
    echo "      eliminating switching spikes on the power rail caused by CPU frequency changes."
    echo "      This is most effective for USB audio dongles which share the Pi's power rail"
    echo "      directly, and for HAT DACs on Pi 5 which has more aggressive power management."

    AVAIL_GOV=""
    if [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors ]; then
        AVAIL_GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors)
    fi
    CURRENT_GOV=""
    if [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ]; then
        CURRENT_GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
    fi

    set_cpu_governor_now() {
        local gov="$1"
        local g
        for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor \
                 /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
            [ -w "$g" ] && echo "$gov" > "$g" 2>/dev/null || true
        done
    }

    reload_cpu_udev() {
        if command -v udevadm >/dev/null 2>&1; then
            udevadm control --reload-rules 2>/dev/null || true
            udevadm trigger --subsystem-match=cpu 2>/dev/null || true
        fi
    }

    if [ -z "$AVAIL_GOV" ] || ! echo "$AVAIL_GOV" | grep -qw powersave; then
        echo "      NOTE: powersave governor is not available on this kernel; skipping."
    else
        CPU_POWERSAVE=false
        if [ -f "$CPU_UDEV_RULE" ] && grep -q 'scaling_governor.*powersave' "$CPU_UDEV_RULE" 2>/dev/null; then
            CPU_POWERSAVE=true
        elif [ -f /etc/default/cpufrequtils ] && grep -q 'GOVERNOR="powersave"' /etc/default/cpufrequtils 2>/dev/null; then
            CPU_POWERSAVE=true
        fi

        if [ "$CPU_POWERSAVE" = false ]; then
            if [ "$AUDIO_TYPE" = "hdmi" ]; then
                echo ""
                echo "      HDMI audio is fully digital and immune to power rail noise."
                echo "      This setting will have no audible effect for HDMI audio users and is"
                echo "      not recommended as it reduces CPU performance for no audio benefit."
                echo -n "Do you want to set the CPU governor to powersave anyway? [y/N]: "
            elif [ "$AUDIO_TYPE" = "usb" ]; then
                echo "      USB audio shares the Pi's 5V rail directly — this is the most"
                echo "      impactful setting for USB audio dongles."
                echo ""
                echo -n "Do you want to set the CPU governor to powersave? [y/N]: "
            else
                echo ""
                echo -n "Do you want to set the CPU governor to powersave? [y/N]: "
            fi
            read -r answer
            answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
            if [ "$answer" = "y" ]; then
                mkdir -p /etc/udev/rules.d
                backup_once "$CPU_UDEV_RULE"
                printf '%s\n' 'KERNEL=="cpu*", SUBSYSTEM=="cpu", ATTR{cpufreq/scaling_governor}="powersave"' > "$CPU_UDEV_RULE"
                chmod 644 "$CPU_UDEV_RULE"
                set_cpu_governor_now powersave
                reload_cpu_udev
                set_cpu_governor_now powersave
                echo "CPU frequency governor set to powersave via $CPU_UDEV_RULE."
                echo "Current governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)"
            fi
        else
            echo ""
            echo "CPU frequency governor is currently configured for powersave (running: ${CURRENT_GOV:-unknown})."
            echo -n "Do you want to re-enable dynamic CPU frequency scaling? [y/N]: "
            read -r answer
            answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
            if [ "$answer" = "y" ]; then
                # Restore the original override if one existed before this script,
                # otherwise remove it so the Raspberry Pi OS ondemand rule applies.
                if [ -f "$CPU_UDEV_RULE" ]; then
                    if [ -f "${CPU_UDEV_RULE}.orig" ]; then
                        cp -a -- "${CPU_UDEV_RULE}.orig" "$CPU_UDEV_RULE"
                    else
                        rm -f "$CPU_UDEV_RULE"
                    fi
                fi
                if [ -f /etc/default/cpufrequtils ]; then
                    backup_once /etc/default/cpufrequtils
                    rm -f /etc/default/cpufrequtils
                fi
                DEFAULT_GOV="ondemand"
                if [ -n "$AVAIL_GOV" ] && ! echo "$AVAIL_GOV" | grep -qw ondemand; then
                    if echo "$AVAIL_GOV" | grep -qw schedutil; then
                        DEFAULT_GOV="schedutil"
                    else
                        DEFAULT_GOV=$(echo "$AVAIL_GOV" | awk '{print $1}')
                    fi
                fi
                set_cpu_governor_now "$DEFAULT_GOV"
                reload_cpu_udev
                set_cpu_governor_now "$DEFAULT_GOV"
                echo "CPU frequency governor restored to $DEFAULT_GOV (active now and on reboot)."
            fi
        fi
    fi
fi

# ============================================================
# Caldera Music installation / update
echo ""
echo "--== Caldera Music Headless ==--"
ensure_user_systemd || exit 1

CALDERA_HOME="$USER_HOME/caldera-music"
CALDERA_BIN="$CALDERA_HOME/caldera-music"
CALDERA_SERVICE_USER="$USER_HOME/.config/systemd/user/caldera-music.service"
CALDERA_PREFS="$USER_HOME/.config/caldera-music/preferences.json"

echo "Fetching Caldera release information..."
LATEST_STABLE=$(fetch_caldera_version "$CALDERA_LATEST_URL")
LATEST_BETA=$(fetch_caldera_version "$CALDERA_BETA_URL")
if [ -z "$LATEST_STABLE" ] && [ -z "$LATEST_BETA" ]; then
    echo "WARNING: Could not fetch Caldera release versions; will rely on installed copy or official installer."
fi

TARGET_BETA="$LATEST_STABLE"
if [ -n "$LATEST_BETA" ] && { [ -z "$LATEST_STABLE" ] || ver_gt "$LATEST_BETA" "$LATEST_STABLE"; }; then
    TARGET_BETA="$LATEST_BETA"
fi

CALDERA_INSTALLED=false
INSTALLED_CALDERA_VERSION=""
INSTALLED_CALDERA_CHANNEL="stable"
if [ -x "$CALDERA_BIN" ]; then
    CALDERA_INSTALLED=true
    if [ -f "$CALDERA_HOME/VERSION" ]; then
        INSTALLED_CALDERA_VERSION=$(tr -d '[:space:]' < "$CALDERA_HOME/VERSION")
    fi
    PREF_CHANNEL=$(as_user "$CALDERA_BIN" --get update.channel 2>/dev/null | tr -d '"\r' | head -1)
    case "$PREF_CHANNEL" in
        beta|stable) INSTALLED_CALDERA_CHANNEL="$PREF_CHANNEL" ;;
    esac
fi

CHOSEN_CALDERA_CHANNEL=""
CALDERA_DO_INSTALL=false
CHANGE_FUTURE_CHANNEL=""
PINNED_CALDERA_VERSION=""

if [ "$CALDERA_INSTALLED" = true ]; then
    echo ""
    echo "Installed build : ${INSTALLED_CALDERA_VERSION:-unknown}"
    echo "Future channel  : $INSTALLED_CALDERA_CHANNEL (used by auto-updates and future script runs)"
    echo "Latest stable   : ${LATEST_STABLE:-unknown}"
    echo "Latest beta     : ${TARGET_BETA:-unknown}"

    STABLE_DOWNGRADE_NOTE=""
    STABLE_TARGET_OLDER=false
    if [ -n "$INSTALLED_CALDERA_VERSION" ] && [ -n "$LATEST_STABLE" ] && ver_gt "$INSTALLED_CALDERA_VERSION" "$LATEST_STABLE"; then
        STABLE_TARGET_OLDER=true
        STABLE_DOWNGRADE_NOTE=" [DOWNGRADE: current $INSTALLED_CALDERA_VERSION is newer than $LATEST_STABLE]"
    fi

    if [ "$INSTALLED_CALDERA_CHANNEL" = "stable" ] && [[ "$INSTALLED_CALDERA_VERSION" == *-* ]]; then
        echo "NOTE: The installed build is a pre-release, but the future channel is stable."
        if [ "$STABLE_TARGET_OLDER" = true ]; then
            NEXT_STABLE_HINT="${INSTALLED_CALDERA_VERSION%%-*}"
            echo "      Auto-updates will not downgrade to older stable ${LATEST_STABLE}."
            echo "      The next automatic stable update will be a stable release derived from"
            echo "      this beta line (e.g. ${NEXT_STABLE_HINT} or newer)."
        else
            echo "      Future stable auto-updates will follow the next newer stable release."
        fi
        echo "      Choose option 3 to keep future updates on beta without changing the current build."
    elif [ "$INSTALLED_CALDERA_CHANNEL" = "beta" ] && [[ "$INSTALLED_CALDERA_VERSION" != *-* ]]; then
        echo "NOTE: The installed build is stable, but the future channel is beta."
        echo "      Future auto-updates will follow the beta channel."
    fi

    BETA_DOWNGRADE_NOTE=""
    if [ -n "$INSTALLED_CALDERA_VERSION" ] && [ -n "$TARGET_BETA" ] && ver_gt "$INSTALLED_CALDERA_VERSION" "$TARGET_BETA"; then
        BETA_DOWNGRADE_NOTE=" [DOWNGRADE: current $INSTALLED_CALDERA_VERSION is newer than $TARGET_BETA]"
    fi

    if [ -n "$CLI_CHANNEL" ]; then
        CHOSEN_CALDERA_CHANNEL="$CLI_CHANNEL"
    else
        echo "Choose an action:"
        echo "  1) Keep current installation and future channel unchanged (no install/update/downgrade)"
        echo "  2) Keep current installation; set future channel to stable (no install/update/downgrade)"
        echo "  3) Keep current installation; set future channel to beta (no install/update/downgrade)"
        echo "  4) Install/update stable ${LATEST_STABLE:-unknown} now (channel -> stable)${STABLE_DOWNGRADE_NOTE}"
        echo "  5) Install/update beta ${TARGET_BETA:-unknown} now (channel -> beta)${BETA_DOWNGRADE_NOTE}"
        echo "  6) Install a particular Caldera version (future channel stays $INSTALLED_CALDERA_CHANNEL)"
        read -r -p "Selection [1]: " action
        action=${action:-1}
        case "$action" in
            1|"") CHOSEN_CALDERA_CHANNEL=""; echo "Keeping current Caldera installation and future channel." ;;
            2) CHOSEN_CALDERA_CHANNEL=""; CHANGE_FUTURE_CHANNEL="stable"; echo "Only future update channel will be set to stable." ;;
            3) CHOSEN_CALDERA_CHANNEL=""; CHANGE_FUTURE_CHANNEL="beta"; echo "Only future update channel will be set to beta." ;;
            4) CHOSEN_CALDERA_CHANNEL="stable" ;;
            5) CHOSEN_CALDERA_CHANNEL="beta" ;;
            6)
                read -r -p "Version to install (e.g. 1.2.1 or 1.2.0-beta.35): " PINNED_CALDERA_VERSION
                PINNED_CALDERA_VERSION=$(printf '%s' "$PINNED_CALDERA_VERSION" | tr -d '[:space:]')
                PINNED_CALDERA_VERSION="${PINNED_CALDERA_VERSION#v}"
                if [ -n "$PINNED_CALDERA_VERSION" ]; then
                    CHOSEN_CALDERA_CHANNEL="$INSTALLED_CALDERA_CHANNEL"
                    echo "Will install Caldera $PINNED_CALDERA_VERSION; future channel remains $CHOSEN_CALDERA_CHANNEL."
                else
                    echo "No version entered; keeping current Caldera installation."
                fi
                ;;
            *) echo "Invalid selection; keeping current Caldera installation and future channel."; CHOSEN_CALDERA_CHANNEL=""; CHANGE_FUTURE_CHANNEL="" ;;
        esac
    fi

    if [ -n "$PINNED_CALDERA_VERSION" ]; then
        CALDERA_DO_INSTALL=true
    elif [ -n "$CHOSEN_CALDERA_CHANNEL" ]; then
        if [ "$CHOSEN_CALDERA_CHANNEL" = "beta" ]; then
            TARGET_VERSION="$TARGET_BETA"
        else
            TARGET_VERSION="$LATEST_STABLE"
        fi
        if [ "$CHOSEN_CALDERA_CHANNEL" = "$INSTALLED_CALDERA_CHANNEL" ] && [ -n "$TARGET_VERSION" ] && [ "$INSTALLED_CALDERA_VERSION" = "$TARGET_VERSION" ]; then
            echo "Caldera is already on the latest $CHOSEN_CALDERA_CHANNEL release ($TARGET_VERSION)."
            if [ -n "$CLI_CHANNEL" ]; then
                CHOSEN_CALDERA_CHANNEL=""
            fi
        else
            CALDERA_DO_INSTALL=true
        fi
    fi
else
    if [ -n "$CLI_CHANNEL" ]; then
        CHOSEN_CALDERA_CHANNEL="$CLI_CHANNEL"
    else
        echo ""
        echo "Select Caldera channel:"
        echo "  1) Stable/current (${LATEST_STABLE:-unknown}) [default]"
        echo "  2) Beta (${TARGET_BETA:-unknown})"
        read -r -p "Selection [1]: " channel_choice
        channel_choice=${channel_choice:-1}
        case "$channel_choice" in
            2) CHOSEN_CALDERA_CHANNEL="beta" ;;
            *) CHOSEN_CALDERA_CHANNEL="stable" ;;
        esac
    fi
    CALDERA_DO_INSTALL=true
fi

if [ "$CALDERA_DO_INSTALL" = true ]; then
    TARGET_DISPLAY="unknown"
    if [ -n "$PINNED_CALDERA_VERSION" ]; then
        TARGET_DISPLAY="${PINNED_CALDERA_VERSION} (pinned)"
    elif [ "$CHOSEN_CALDERA_CHANNEL" = "beta" ]; then
        TARGET_DISPLAY="$TARGET_BETA"
    else
        TARGET_DISPLAY="$LATEST_STABLE"
    fi
    echo ""
    echo "--== Installing/updating Caldera ($CHOSEN_CALDERA_CHANNEL: ${TARGET_DISPLAY}) ==--"
    backup_once "$CALDERA_PREFS"
    TMP_CALDERA_INSTALL=$(mktemp)
    if ! curl -fsSL "$CALDERA_INSTALL_URL" -o "$TMP_CALDERA_INSTALL"; then
        echo "ERROR: Failed to download Caldera installer from $CALDERA_INSTALL_URL"
        rm -f "$TMP_CALDERA_INSTALL"
        exit 1
    fi
    chmod 644 "$TMP_CALDERA_INSTALL"
    CALDERA_INSTALL_ARGS=("--${CHOSEN_CALDERA_CHANNEL}")
    if [ -n "$PINNED_CALDERA_VERSION" ]; then
        CALDERA_INSTALL_ARGS+=("--version" "$PINNED_CALDERA_VERSION")
    fi
    if ! as_user bash "$TMP_CALDERA_INSTALL" "${CALDERA_INSTALL_ARGS[@]}"; then
        echo "ERROR: Caldera installer failed."
        rm -f "$TMP_CALDERA_INSTALL"
        exit 1
    fi
    rm -f "$TMP_CALDERA_INSTALL"
    if [ -f "$CALDERA_HOME/VERSION" ]; then
        INSTALLED_CALDERA_VERSION=$(tr -d '[:space:]' < "$CALDERA_HOME/VERSION")
    fi
    INSTALLED_CALDERA_CHANNEL="$CHOSEN_CALDERA_CHANNEL"
    echo "Caldera ${INSTALLED_CALDERA_VERSION:-unknown} installed on channel $INSTALLED_CALDERA_CHANNEL"
    CALDERA_CHANGED=true
fi

# Ensure user service file exists even when install was skipped.
if [ -x "$CALDERA_BIN" ] && [ ! -f "$CALDERA_SERVICE_USER" ] && [ -f "$CALDERA_HOME/caldera-music.service" ]; then
    as_user mkdir -p "$(dirname "$CALDERA_SERVICE_USER")"
    as_user cp "$CALDERA_HOME/caldera-music.service" "$CALDERA_SERVICE_USER"
    as_user systemctl --user daemon-reload
    echo "Restored Caldera user service file."
fi

# Make caldera-music available from anywhere via /usr/local/bin.
# Do not symlink the wrapper: its dirname($0) resolution needs the real path.
if [ -x "$CALDERA_BIN" ]; then
    CALDERA_PATH_WRAPPER="/usr/local/bin/caldera-music"
    TMP_CALDERA_WRAPPER=$(mktemp)
    cat > "$TMP_CALDERA_WRAPPER" <<EOF
#!/bin/sh
exec "$CALDERA_BIN" "\$@"
EOF
    chmod 755 "$TMP_CALDERA_WRAPPER"
    if [ -f "$CALDERA_PATH_WRAPPER" ] && cmp -s "$CALDERA_PATH_WRAPPER" "$TMP_CALDERA_WRAPPER"; then
        echo "$CALDERA_PATH_WRAPPER already up to date"
        rm -f "$TMP_CALDERA_WRAPPER"
    else
        backup_once "$CALDERA_PATH_WRAPPER"
        install -m 755 "$TMP_CALDERA_WRAPPER" "$CALDERA_PATH_WRAPPER"
        rm -f "$TMP_CALDERA_WRAPPER"
        echo "Installed $CALDERA_PATH_WRAPPER -> $CALDERA_BIN"
    fi
fi

if [ -x "$CALDERA_BIN" ]; then
    # One player/device name is used for both Caldera and AirPlay.
    EXISTING_PLAYER_NAME=$(as_user "$CALDERA_BIN" --get companion.clientName 2>/dev/null | tr -d '"\r' | head -1)
    EXISTING_AIRPLAY_NAME=""
    if [ -f /etc/shairport-sync.conf ]; then
        EXISTING_AIRPLAY_NAME=$(sed -n 's/^[[:space:]]*name[[:space:]]*=[[:space:]]*"\(.*\)";.*/\1/p' /etc/shairport-sync.conf | head -1)
    fi
    DEFAULT_PLAYER_NAME="${EXISTING_PLAYER_NAME:-${HOST:-$(hostname -s)}}"
    echo ""
    echo "--== Player / device name ==--"
    echo "This name will be used for both Caldera and AirPlay."
    echo "Current Caldera name: ${EXISTING_PLAYER_NAME:-not set}"
    echo "Current AirPlay name: ${EXISTING_AIRPLAY_NAME:-not set}"
    read -e -p "Player/device name (default: $DEFAULT_PLAYER_NAME): " -i "$DEFAULT_PLAYER_NAME" PLAYER_NAME
    PLAYER_NAME=$(printf '%s' "$PLAYER_NAME" | tr -d '"\\' | cut -c1-50)
    [ -n "$PLAYER_NAME" ] || PLAYER_NAME="$DEFAULT_PLAYER_NAME"

    # Bit-perfect preset selected for this install.
    CALDERA_PREF_KEYS=("audio.sampleRate" "audio.masterVolume" "player.loudnessLeveling" "player.sweetFades" "companion.clientName")
    CALDERA_PREF_VALS=("0" "100" "no" "no" "$PLAYER_NAME")
    # Caldera 1.2+/beta adds limiter and dither, both enabled by default.
    # Disable them for the strict bit-perfect preset, but only if this build supports them.
    CALDERA_SUPPORTED_KEYS=$(as_user "$CALDERA_BIN" --prefs 2>/dev/null | sed -n 's/^\([a-zA-Z0-9._]*\)=.*/\1/p')
    if printf '%s\n' "$CALDERA_SUPPORTED_KEYS" | grep -qx 'audio.dither'; then
        CALDERA_PREF_KEYS+=("audio.dither")
        CALDERA_PREF_VALS+=("no")
    fi
    if printf '%s\n' "$CALDERA_SUPPORTED_KEYS" | grep -qx 'audio.limiter'; then
        CALDERA_PREF_KEYS+=("audio.limiter")
        CALDERA_PREF_VALS+=("no")
    fi
    if [ -n "$CHANGE_FUTURE_CHANNEL" ]; then
        CALDERA_PREF_KEYS+=("update.channel")
        CALDERA_PREF_VALS+=("$CHANGE_FUTURE_CHANNEL")
    fi
    PREF_CHANGES=()
    for i in "${!CALDERA_PREF_KEYS[@]}"; do
        key="${CALDERA_PREF_KEYS[$i]}"
        want="${CALDERA_PREF_VALS[$i]}"
        current=$(as_user "$CALDERA_BIN" --get "$key" 2>/dev/null | tr -d '"\r' | head -1)
        if [ "$current" != "$want" ]; then
            PREF_CHANGES+=("${key}=${want}")
        fi
    done

    CALDERA_NEED_START=false
    if [ "${#PREF_CHANGES[@]}" -gt 0 ]; then
        if as_user systemctl --user is-active --quiet caldera-music.service; then
            as_user systemctl --user stop caldera-music.service
            CALDERA_NEED_START=true
        fi
        backup_once "$CALDERA_PREFS"
        for change in "${PREF_CHANGES[@]}"; do
            echo "Setting Caldera preference: $change"
            as_user "$CALDERA_BIN" --set "$change"
        done
        CALDERA_NEED_START=true
        CALDERA_CHANGED=true
    fi
    if [ -n "$CHANGE_FUTURE_CHANNEL" ]; then
        INSTALLED_CALDERA_CHANNEL="$CHANGE_FUTURE_CHANNEL"
    fi

    # Authentication
    CALDERA_TOKEN=$(as_user "$CALDERA_BIN" --get plex.token 2>/dev/null | tr -d '"\r' | head -1)
    if [ -z "$CALDERA_TOKEN" ]; then
        echo ""
        echo "Caldera is not signed in to Plex."
        echo "Login uses a PIN entered at https://plex.tv/link."
        echo -n "Run interactive Plex login now? [Y/n]: "
        read -r answer
        answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
        if [ "$answer" != "n" ]; then
            if as_user "$CALDERA_BIN" --login --player-name "$PLAYER_NAME" --device default; then
                CALDERA_TOKEN=$(as_user "$CALDERA_BIN" --get plex.token 2>/dev/null | tr -d '"\r' | head -1)
                if [ -n "$CALDERA_TOKEN" ]; then
                    echo "Caldera login completed."
                else
                    echo "WARNING: Caldera login finished but no Plex token was saved."
                fi
                CALDERA_NEED_START=true
            else
                echo "WARNING: Caldera login did not complete. You can re-run:"
                echo "  $CALDERA_BIN --login --player-name \"$PLAYER_NAME\" --device default"
            fi
        fi
    else
        echo "Caldera is already signed in to Plex."
    fi

    as_user systemctl --user daemon-reload
    as_user systemctl --user enable caldera-music.service >/dev/null 2>&1 || echo "WARNING: Could not enable caldera-music.service"
    if [ "$CALDERA_NEED_START" = true ]; then
        as_user systemctl --user restart caldera-music.service || echo "WARNING: Could not restart caldera-music.service"
    elif ! as_user systemctl --user is-active --quiet caldera-music.service; then
        as_user systemctl --user start caldera-music.service || echo "WARNING: Could not start caldera-music.service"
    fi
    echo "Caldera service enabled and running as user $USER."
    as_user systemctl --user --no-pager --lines=0 status caldera-music.service 2>/dev/null | head -12 || true
fi

# ============================================================
# Optional AirPlay 2 (shairport-sync + nqptp from source)
get_bin_version() {
    local bin="$1"
    [ -x "$bin" ] || return 1
    "$bin" -V 2>&1 | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1
}

install_airplay_build_deps() {
    echo ""
    echo "--== Installing AirPlay 2 build dependencies ==--"
    apt-get update >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends \
        build-essential git autoconf automake libtool pkg-config \
        libpopt-dev libconfig-dev libasound2-dev avahi-daemon \
        libavahi-client-dev libssl-dev libsoxr-dev \
        libplist-dev libsodium-dev uuid-dev libgcrypt-dev xxd libplist-utils \
        libavutil-dev libavcodec-dev libavformat-dev systemd-dev || {
        echo "ERROR: Failed to install AirPlay 2 build dependencies."
        return 1
    }
    systemctl enable --now avahi-daemon >/dev/null 2>&1 || true
    return 0
}

build_nqptp() {
    local version="$1" build_dir="$2"
    rm -rf "$build_dir/nqptp"
    echo "Building nqptp $version..."
    git clone --depth 1 --branch "$version" "$AIRPLAY_NQ_REPO" "$build_dir/nqptp" || return 1
    (
        cd "$build_dir/nqptp" || exit 1
        autoreconf -fi || exit 1
        ./configure --with-systemd-startup || exit 1
        make -j"$(nproc)" || exit 1
        make install || exit 1
    )
}

build_shairport_sync() {
    local version="$1" build_dir="$2"
    rm -rf "$build_dir/shairport-sync"
    echo "Building shairport-sync $version..."
    git clone --depth 1 --branch "$version" "$AIRPLAY_SP_REPO" "$build_dir/shairport-sync" || return 1
    (
        cd "$build_dir/shairport-sync" || exit 1
        autoreconf -fi || exit 1
        ./configure --sysconfdir=/etc --with-alsa --with-soxr --with-avahi \
            --with-ssl=openssl --with-systemd-startup --with-airplay-2 || exit 1
        make -j"$(nproc)" || exit 1
        make install || exit 1
    )
}

AIRPLAY_CONFIG_CHANGED=false
write_airplay_config() {
    local conf="/etc/shairport-sync.conf"
    local default_name="${PLAYER_NAME:-${HOST:-$(hostname -s)}}"
    local airplay_name="$default_name"
    airplay_name=$(printf '%s' "$airplay_name" | tr -d '"\\' | cut -c1-50)
    [ -n "$airplay_name" ] || airplay_name="$default_name"
    local tmp
    tmp=$(mktemp)
    cat > "$tmp" <<EOF
# Managed by install_Caldera_pi.sh
general =
{
    name = "$airplay_name";
    service_type = "airplay2";
};

alsa =
{
    output_device = "default";
};
EOF
    if [ -f "$conf" ] && cmp -s "$conf" "$tmp"; then
        echo "AirPlay configuration already up to date (name: $airplay_name)"
        rm -f "$tmp"
        return 0
    fi
    if [ -f "$conf" ] && ! grep -q '^# Managed by install_Caldera_pi.sh' "$conf"; then
        echo "Backing up existing /etc/shairport-sync.conf before replacing it."
    fi
    backup_once "$conf"
    install -m 644 "$tmp" "$conf"
    rm -f "$tmp"
    AIRPLAY_CONFIG_CHANGED=true
    echo "Wrote AirPlay 2 configuration to $conf (name: $airplay_name)"
}

echo ""
echo "--== AirPlay / AirPlay 2 (shairport-sync) ==--"
SP_BIN=""
NQ_BIN=""
for candidate in /usr/local/bin/shairport-sync /usr/bin/shairport-sync; do
    if [ -x "$candidate" ]; then SP_BIN="$candidate"; break; fi
done
for candidate in /usr/local/bin/nqptp /usr/bin/nqptp; do
    if [ -x "$candidate" ]; then NQ_BIN="$candidate"; break; fi
done

SP_INSTALLED_VERSION=""
NQ_INSTALLED_VERSION=""
if [ -n "$SP_BIN" ]; then
    SP_INSTALLED_VERSION=$(get_bin_version "$SP_BIN" || true)
fi
if [ -n "$NQ_BIN" ]; then
    NQ_INSTALLED_VERSION=$(get_bin_version "$NQ_BIN" || true)
fi

AIRPLAY2_BUILT=false
if [ -n "$SP_BIN" ] && [ -n "$NQ_BIN" ] && "$SP_BIN" -V 2>&1 | grep -q 'AirPlay2'; then
    AIRPLAY2_BUILT=true
fi

LATEST_SP_TAG=$(fetch_github_latest_tag "$AIRPLAY_SP_LATEST_URL")
LATEST_NQ_TAG=$(fetch_github_latest_tag "$AIRPLAY_NQ_LATEST_URL")
case "$LATEST_SP_TAG" in [0-9]*) ;; *) LATEST_SP_TAG="" ;; esac
case "$LATEST_NQ_TAG" in [0-9]*) ;; *) LATEST_NQ_TAG="" ;; esac

if [ "$AIRPLAY2_BUILT" = true ]; then
    echo "AirPlay 2 already installed:"
    echo "  nqptp:           ${NQ_INSTALLED_VERSION:-unknown} ($NQ_BIN)"
    echo "  shairport-sync:  ${SP_INSTALLED_VERSION:-unknown} (AirPlay2) ($SP_BIN)"
    echo "Latest available:"
    echo "  nqptp:           ${LATEST_NQ_TAG:-unknown}"
    echo "  shairport-sync:  ${LATEST_SP_TAG:-unknown}"

    UPGRADE_NQ=false
    UPGRADE_SP=false
    if [ -n "$LATEST_NQ_TAG" ] && { [ -z "$NQ_INSTALLED_VERSION" ] || ver_gt "$LATEST_NQ_TAG" "$NQ_INSTALLED_VERSION"; }; then
        UPGRADE_NQ=true
    fi
    if [ -n "$LATEST_SP_TAG" ] && { [ -z "$SP_INSTALLED_VERSION" ] || ver_gt "$LATEST_SP_TAG" "$SP_INSTALLED_VERSION"; }; then
        UPGRADE_SP=true
    fi

    AIRPLAY_DO_UPGRADE=false
    if [ "$UPGRADE_NQ" = true ] || [ "$UPGRADE_SP" = true ]; then
        echo ""
        echo "Newer AirPlay 2 component(s) are available."
        echo "WARNING: Compiling shairport-sync/nqptp from source can take 5-10 minutes"
        echo "         on a Pi 4/5 (longer on a Pi 3)."
        echo -n "Upgrade AirPlay 2 components now? [y/N]: "
        read -r answer
        answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
        if [ "$answer" = "y" ]; then
            AIRPLAY_DO_UPGRADE=true
        else
            echo "Skipping AirPlay 2 upgrade."
        fi
    else
        echo "AirPlay 2 components are already up to date."
    fi

    if [ "$AIRPLAY_DO_UPGRADE" = true ]; then
        if [ -z "$LATEST_SP_TAG" ] || [ -z "$LATEST_NQ_TAG" ]; then
            echo "ERROR: Could not determine latest AirPlay component versions."
        else
            install_airplay_build_deps || exit 1
            BUILD_DIR=$(mktemp -d)
            if [ "$UPGRADE_NQ" = true ] || [ "$UPGRADE_SP" = true ]; then
                # If either needs updating, ensure both requested tags are installed.
                [ "$UPGRADE_SP" = true ] && { build_shairport_sync "$LATEST_SP_TAG" "$BUILD_DIR" || { rm -rf "$BUILD_DIR"; exit 1; }; }
                [ "$UPGRADE_NQ" = true ] && { build_nqptp "$LATEST_NQ_TAG" "$BUILD_DIR" || { rm -rf "$BUILD_DIR"; exit 1; }; }
                rm -rf "$BUILD_DIR"
                systemctl daemon-reload
                systemctl enable nqptp.service >/dev/null 2>&1 || true
                systemctl restart nqptp.service || true
                systemctl enable shairport-sync.service >/dev/null 2>&1 || true
                systemctl restart shairport-sync.service || true
                AIRPLAY_INSTALLED_BY_SCRIPT=true
            fi
        fi
    fi

    if [ -z "$LATEST_SP_TAG" ] || [ -z "$LATEST_NQ_TAG" ]; then
        echo "WARNING: Could not check the latest AirPlay component versions."
    fi
    write_airplay_config
    systemctl enable nqptp.service >/dev/null 2>&1 || true
    systemctl start nqptp.service >/dev/null 2>&1 || true
    systemctl enable shairport-sync.service >/dev/null 2>&1 || true
    if [ "$AIRPLAY_CONFIG_CHANGED" = true ]; then
        systemctl restart shairport-sync.service || true
    else
        systemctl start shairport-sync.service >/dev/null 2>&1 || true
    fi
    echo "AirPlay 2 service status:"
    systemctl --no-pager --lines=0 status nqptp.service shairport-sync.service 2>/dev/null | grep -E '●|Active:' | head -6 || true
    AIRPLAY_INSTALLED_BY_SCRIPT=true
else
    if [ "$CLI_AIRPLAY" = "no" ]; then
        echo "Skipping AirPlay 2 installation (--no-airplay)."
    else
        echo "Trixie's apt shairport-sync is classic AirPlay only (no AirPlay 2)."
        echo "AirPlay 2 requires building nqptp and shairport-sync from source."
        echo "WARNING: Compilation can take 5-10 minutes on a Pi 4/5 (longer on a Pi 3)."
        if [ "$CLI_AIRPLAY" = "yes" ]; then
            INSTALL_AIRPLAY="y"
        else
            echo -n "Install AirPlay 2 support now (source build)? [y/N]: "
            read -r answer
            answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
            if [ "$answer" = "y" ]; then
                INSTALL_AIRPLAY="y"
            else
                INSTALL_AIRPLAY="n"
            fi
        fi

        if [ "$INSTALL_AIRPLAY" = "y" ]; then
            if [ -z "$LATEST_SP_TAG" ] || [ -z "$LATEST_NQ_TAG" ]; then
                echo "ERROR: Could not determine latest AirPlay 2 component versions."
            else
                echo "Building AirPlay 2 from source: nqptp $LATEST_NQ_TAG + shairport-sync $LATEST_SP_TAG"
                install_airplay_build_deps || exit 1
                BUILD_DIR=$(mktemp -d)
                if ! build_nqptp "$LATEST_NQ_TAG" "$BUILD_DIR"; then
                    rm -rf "$BUILD_DIR"
                    echo "ERROR: nqptp build failed."
                    exit 1
                fi
                if ! build_shairport_sync "$LATEST_SP_TAG" "$BUILD_DIR"; then
                    rm -rf "$BUILD_DIR"
                    echo "ERROR: shairport-sync build failed."
                    exit 1
                fi
                rm -rf "$BUILD_DIR"

                if [ ! -x /usr/local/bin/shairport-sync ] || ! /usr/local/bin/shairport-sync -V 2>&1 | grep -q 'AirPlay2'; then
                    echo "ERROR: shairport-sync was built without AirPlay 2 support."
                    exit 1
                fi

                systemctl daemon-reload
                systemctl enable nqptp.service >/dev/null 2>&1 || true
                systemctl restart nqptp.service || true
                write_airplay_config
                systemctl enable shairport-sync.service >/dev/null 2>&1 || true
                systemctl restart shairport-sync.service || true
                echo "AirPlay 2 installed and started."
                systemctl --no-pager --lines=0 status nqptp.service shairport-sync.service 2>/dev/null | grep -E '●|Active:' | head -6 || true
                AIRPLAY_INSTALLED_BY_SCRIPT=true
            fi
        fi
    fi
fi

# ============================================================
# Update MOTD
echo ""
echo "--== Updating motd ==--"
MOTD_FILE="/etc/update-motd.d/20-logo"
TMP_MOTD=$(mktemp)
cat > "$TMP_MOTD" <<'EOF'
#!/bin/sh
echo ""
echo "   ██████╗ █████╗ ██╗     ██████╗ ███████╗██████╗  █████╗"
echo "  ██╔════╝██╔══██╗██║     ██╔══██╗██╔════╝██╔══██╗██╔══██╗"
echo "  ██║     ███████║██║     ██║  ██║█████╗  ██████╔╝███████║"
echo "  ██║     ██╔══██║██║     ██║  ██║██╔══╝  ██╔══██╗██╔══██║"
echo "  ╚██████╗██║  ██║███████╗██████╔╝███████╗██║  ██║██║  ██║"
echo "   ╚═════╝╚═╝  ╚═╝╚══════╝╚═════╝ ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝"
echo ""
echo " Caldera Music Headless"
echo " Version  : $(cat __CALDERA_VERSION_FILE__ 2>/dev/null || echo unknown)"
for airplay_bin in /usr/local/bin/shairport-sync /usr/bin/shairport-sync; do
    if [ -x "$airplay_bin" ]; then
        airplay_version=$("$airplay_bin" -V 2>&1 | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)
        echo " AirPlay  : ${airplay_version:-unknown}"
        break
    fi
done
echo " Hardware : $(tr -d '\0' < /proc/device-tree/model 2>/dev/null || echo Unknown)"
. /etc/os-release 2>/dev/null
echo " OS       : Raspberry Pi OS (${VERSION_CODENAME:-unknown})"
if [ -f "__CALDERA_WEB_INDEX__" ]; then
    echo " Web UI   : http://$(hostname -s 2>/dev/null || hostname):32500/"
fi
echo ""
EOF
sed -i "s|__CALDERA_VERSION_FILE__|$USER_HOME/caldera-music/VERSION|g; s|__CALDERA_WEB_INDEX__|$CALDERA_HOME/share/plexamp-web/index.html|g" "$TMP_MOTD"
chmod 755 "$TMP_MOTD"
if [ -f "$MOTD_FILE" ] && cmp -s "$MOTD_FILE" "$TMP_MOTD"; then
    echo "motd already up to date"
    rm -f "$TMP_MOTD"
else
    backup_once "$MOTD_FILE"
    install -m 755 "$TMP_MOTD" "$MOTD_FILE"
    rm -f "$TMP_MOTD"
    echo "Updated motd"
fi

# ============================================================
# OS update
echo ""
echo "--== Updating host OS ==--"
echo -n "Do you want to run full OS update? [y/N]: "
read -r answer
answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
if [ "$answer" = "y" ]; then
    echo "Performing OS update"
    OS_PRE_KERNEL_PKGS=$(dpkg-query -W -f='${Package} ${Version}\n' 2>/dev/null \
        | grep -E '^(linux-image|raspberrypi-kernel|raspberrypi-bootloader|raspberrypi-firmware)' || true)
    apt-get update --allow-releaseinfo-change || true
    apt-get upgrade -y
    apt-get full-upgrade -y
    apt-get autoremove --purge -y
    OS_POST_KERNEL_PKGS=$(dpkg-query -W -f='${Package} ${Version}\n' 2>/dev/null \
        | grep -E '^(linux-image|raspberrypi-kernel|raspberrypi-bootloader|raspberrypi-firmware)' || true)
    if [ "$OS_PRE_KERNEL_PKGS" != "$OS_POST_KERNEL_PKGS" ] || [ -f /var/run/reboot-required ]; then
        OS_REBOOT_RECOMMENDED=true
    fi
    echo "OS update completed"
fi

# ============================================================
# End of script
echo ""
echo "Script completed successfully"
echo ""
echo "      Caldera Music Headless:"
echo "      Version : ${INSTALLED_CALDERA_VERSION:-unknown}"
echo "      Channel : ${INSTALLED_CALDERA_CHANNEL:-unknown}"
if [ -n "$CHANGE_FUTURE_CHANNEL" ]; then
    echo "      Future update channel set to ${CHANGE_FUTURE_CHANNEL}; installed version remains ${INSTALLED_CALDERA_VERSION:-unknown}."
fi
echo "      Service : systemctl --user status caldera-music.service"
echo "      Command : caldera-music (installed at $CALDERA_BIN)"
echo "      Preferences: caldera-music --prefs"
echo "      Audio devices: caldera-music --list-devices"
echo "        (device may show 'busy' while the caldera-music service holds it)"
if [ -f "$CALDERA_HOME/share/plexamp-web/index.html" ]; then
    WEB_PORT=$(as_user "$CALDERA_BIN" --get companion.port 2>/dev/null | tr -d '"\r' | head -1)
    [ -n "$WEB_PORT" ] || WEB_PORT="32500"
    WEB_HOSTNAME="${HOST:-$(hostname -s 2>/dev/null || hostname)}"
    WEB_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
    echo "      Web UI:"
    echo "        http://${WEB_HOSTNAME}:${WEB_PORT}/"
    if [ -n "$WEB_IP" ]; then
        echo "        http://${WEB_IP}:${WEB_PORT}/"
    fi
else
    echo "      Web UI: not available in this Caldera version"
    echo "        (stable 1.1.x does not bundle plexamp-web; 1.2 beta+ does)"
fi
echo ""
echo "      Bit-perfect preset applied:"
echo "        audio.sampleRate=0 (match source)"
echo "        audio.masterVolume=100"
echo "        player.loudnessLeveling=no"
echo "        player.sweetFades=no"
if printf '%s\n' "${CALDERA_SUPPORTED_KEYS:-}" | grep -qx 'audio.dither'; then
    echo "        audio.dither=no"
fi
if printf '%s\n' "${CALDERA_SUPPORTED_KEYS:-}" | grep -qx 'audio.limiter'; then
    echo "        audio.limiter=no"
fi
echo "      NOTE: master volume 100 is full-scale output; adjust volume on your"
echo "      amplifier/DAC or in Plexamp (software volume will affect bit-perfection)."
echo ""
FINAL_CALDERA_TOKEN=""
if [ -x "$CALDERA_BIN" ]; then
    FINAL_CALDERA_TOKEN=$(as_user "$CALDERA_BIN" --get plex.token 2>/dev/null | tr -d '"\r' | head -1)
fi
if [ -z "$FINAL_CALDERA_TOKEN" ]; then
    PLAYER_NAME_DISPLAY="${PLAYER_NAME:-${HOST:-$(hostname -s)}}"
    echo "      Caldera still needs Plex authentication. As user $USER run:"
    echo "        $CALDERA_BIN --login --player-name \"$PLAYER_NAME_DISPLAY\" --device default"
    echo "      Then visit https://plex.tv/link and enter the PIN shown."
    echo ""
fi
if [ "$AIRPLAY_INSTALLED_BY_SCRIPT" = true ]; then
    echo "      AirPlay 2:"
    echo "        systemctl status nqptp.service shairport-sync.service"
    echo "        Config: /etc/shairport-sync.conf"
    echo "        With Caldera stable 1.1.x, wait ~5 seconds after stopping Caldera"
    echo "        playback before starting AirPlay, and stop AirPlay before starting"
    echo "        Caldera playback so both can share the same DAC."
    echo ""
fi
if [ "$REBOOT_REQUIRED" = true ]; then
    echo "      A reboot is required to activate config.txt/audio/hostname changes:"
    echo "        sudo reboot"
    echo "      After reboot verify with: aplay -l"
    echo "        $CALDERA_BIN --list-devices"
    echo ""
elif [ "$AUDIO_CONFIG_PERFORMED" = true ]; then
    echo "      Audio output (HAT / USB / HDMI) was configured in this run."
    echo "      A reboot may be required to activate the audio configuration, especially"
    echo "      if the DAC/HDMI card is not listed yet. If in doubt, reboot:"
    echo "        sudo reboot"
    echo "      Then verify with:"
    echo "        aplay -l"
    echo "        $CALDERA_BIN --list-devices"
    echo ""
fi
if [ "$REBOOT_REQUIRED" != true ] && [ "$AUDIO_CONFIG_PERFORMED" != true ]; then
    if [ "$CALDERA_CHANGED" = true ] || [ "$OS_REBOOT_RECOMMENDED" = true ]; then
        echo "      A reboot is recommended:"
        if [ "$CALDERA_CHANGED" = true ]; then
            echo "        - Caldera was installed/updated/changed in this run; a reboot"
            echo "          ensures Caldera starts fresh and re-reads its library."
        fi
        if [ "$OS_REBOOT_RECOMMENDED" = true ]; then
            echo "        - Kernel/firmware/system updates were installed; a reboot activates them."
        fi
        echo "        sudo reboot"
        echo ""
    fi
fi
if [ "$REBOOT_REQUIRED" != true ] && [ "$AUDIO_CONFIG_PERFORMED" != true ]; then
    echo "      If using a HAT, verify the device appears after reboot:"
    echo "        aplay -l"
    echo "        $CALDERA_BIN --list-devices"
    echo ""
fi
echo "      Hardware mixer check:"
report_hardware_mixers
if [ "$REBOOT_REQUIRED" = true ]; then
    echo "        If the newly configured card is not active yet, re-run this check after reboot."
fi
echo ""
