# Caldera-installer for Raspberry Pi OS Trixie

## Table of Contents
- [Caldera-installer for Raspberry Pi OS Trixie](#caldera-installer-for-raspberry-pi-os-trixie)
  - [Overview](#overview)
  - [Install Raspberry Pi OS using Raspberry Pi Imager](#install-raspberry-pi-os-using-raspberry-pi-imager)
  - [Executing the installer](#executing-the-installer)
  - [Script options](#script-options)
  - [Re-running the script](#re-running-the-script)
  - [Troubleshooting](#troubleshooting)

For hardware notes, supported HATs and overlays, paths, update details, AirPlay notes and troubleshooting, see the accompanying [WIKI.md](WIKI.md).

The script is maintained for **Raspberry Pi OS Trixie (Debian 13)**, 64-bit recommended, on Raspberry Pi 3/4/5. DietPi support is currently omitted.

This script installs and configures **Caldera Music Headless**, the headless Plex player from the creator of Plexamp. Caldera runs as a user systemd service and is controlled from Plexamp/Plex. Caldera 1.2 beta+ also serves a Web UI on port `32500`.

The installer handles:
- Audio output: HiFiBerry, Allo/InnoMaker, JustBoom, Audiophonics, HDMI, or USB audio
- Caldera installation/upgrade with a remembered stable/beta update channel
- Shared player/device name for Caldera and AirPlay
- Optional AirPlay 2 support built from source (`shairport-sync` + `nqptp`)
- Optional bit-perfect preset, hostname, timezone, Wi-Fi country, editor, IPv6, audio enhancements, MOTD, and OS update
- First-run `.orig` backups and idempotent configuration

---

# Install Raspberry Pi OS using Raspberry Pi Imager

[Download and install Raspberry Pi Imager](https://www.raspberrypi.com/software/) on a computer with an SD card reader, insert the media, and run Raspberry Pi Imager.

[Select the Raspberry Pi model:](https://www.raspberrypi.com/software/)
<br /> <img src="01_RPi-imager_Pick_Model.png" width="500">

[Choose Raspberry Pi OS (other) and Raspberry Pi OS Lite (64-bit):](https://www.raspberrypi.com/software/)
<br /> <img src="02_RPi-imager_OS-Other_PiOS-Lite64.png" width="500">

[Select the storage media:](https://www.raspberrypi.com/software/)
<br /> <img src="03_RPi-imager_StorageDevice.png" width="500">

[Choose hostname:](https://www.raspberrypi.com/software/)
<br /> <img src="04_RPi-imager_HostName.png" width="500">

[Set localisation:](https://www.raspberrypi.com/software/)
<br /> <img src="05_RPi-imager_Localisation.png" width="500">

[Choose username and password:](https://www.raspberrypi.com/software/)
<br /> <img src="06_RPi-imager_UserPass.png" width="500">

[Set up Wi-Fi if needed:](https://www.raspberrypi.com/software/)
<br /> <img src="07_RPi-imager_WiFi.png" width="500">

[Enable SSH:](https://www.raspberrypi.com/software/)
<br /> <img src="08_RPi-imager_EnableSSH.png" width="500">

[Enable Raspberry Pi Connect if wanted:](https://www.raspberrypi.com/software/)
<br /> <img src="09_RPi-imager_PiConnect.png" width="500">

[Confirm settings:](https://www.raspberrypi.com/software/)
<br /> <img src="10_RPi-imager_Confirm.png" width="500">

[Write and verify the media:](https://www.raspberrypi.com/software/)
<br /> <img src="11_RPi-imager_WriteVerify.png" width="500">

[Wait for completion:](https://www.raspberrypi.com/software/)
<br /> <img src="12_RPi-imager_Complete.png" width="500">

Once done, the media should automatically unmount/eject; insert it into the Raspberry Pi and boot.

---

## Executing the installer

Copy the script to the Pi and run it as root. Replace `<user>` and `<hostname>` with your values:

```bash
scp install_Caldera_pi.sh <user>@<hostname>.local:/tmp/
ssh <user>@<hostname>.local
sudo bash /tmp/install_Caldera_pi.sh
```

If the script is hosted in a Git repository, you can also run it directly:

```bash
sudo bash <(wget -qO- https://raw.githubusercontent.com/<USER>/<REPO>/main/install_Caldera_pi.sh)
```

The script must run as root (`sudo`). It detects the normal login user via `SUDO_USER`.

---

## Script options

```text
Usage: sudo bash install_Caldera_pi.sh [--stable | --beta] [--airplay | --no-airplay]

  --stable      Install/update Caldera from the stable channel
  --beta        Install/update Caldera from the beta channel
  --airplay     Build/install AirPlay 2 support without the initial opt-in question
  --no-airplay  Skip the AirPlay 2 section
  -h, --help    Show this help
```

Without `--stable`/`--beta`, a fresh install prompts for the channel, defaulting to stable.

---

## Re-running the script

The script is safe to re-run. It preserves existing `.orig` backups, updates managed `config.txt` blocks instead of duplicating them, skips already-present packages/groups, and only changes Caldera preferences when needed.

For an existing Caldera install it shows the installed build, current future channel, and latest available stable/beta builds. You can keep everything unchanged, change **only the future update channel**, or explicitly install/update stable or beta now. Update target downgrades are marked `[DOWNGRADE]`; auto-updates do not replace a newer beta with an older stable release. See [Update channels and upgrades](WIKI.md#update-channels-and-upgrades) for the full menu and behavior.

Reboot when the script says a reboot is required for `config.txt`, hostname, or audio-device activation.

---

## Troubleshooting

See [Troubleshooting in WIKI.md](WIKI.md#troubleshooting) for common topics:

- `caldera-music: command not found`
- `Device or resource busy` from `--list-devices`
- Need to reboot after HAT/USB/HDMI configuration
- Plex login/PIN
- Web UI 404 on stable 1.1.x
- AirPlay build/visibility and Ethernet vs Wi-Fi
- Hardware mixer / `alsamixer` / `alsactl store`
- HAT detection and missing cards
