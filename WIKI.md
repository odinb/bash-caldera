# Caldera Music Headless for Raspberry Pi

## Table of Contents

- [Caldera Music Headless for Raspberry Pi](#caldera-music-headless-for-raspberry-pi)
  - [Overview](#overview)
  - [Supported audio outputs](#supported-audio-outputs)
    - [HiFiBerry HATs](#hifiberry-hats)
    - [Allo / InnoMaker HATs](#allo--innomaker-hats)
    - [JustBoom HATs](#justboom-hats)
    - [Audiophonics HATs](#audiophonics-hats)
    - [HDMI audio](#hdmi-audio)
    - [USB audio](#usb-audio)
  - [Hardware notes](#hardware-notes)
    - [Power supply](#power-supply)
    - [Case and cooling](#case-and-cooling)
    - [IR / GPIO](#ir--gpio)
  - [Installation](#installation)
  - [Files and paths](#files-and-paths)
  - [Service and command reference](#service-and-command-reference)
  - [Player name and AirPlay name](#player-name-and-airplay-name)
  - [Update channels and upgrades](#update-channels-and-upgrades)
  - [Bit-perfect preset](#bit-perfect-preset)
  - [Web UI and settings](#web-ui-and-settings)
  - [AirPlay / AirPlay 2](#airplay--airplay-2)
  - [Audio enhancement options](#audio-enhancement-options)
  - [Backups and idempotency](#backups-and-idempotency)
  - [Troubleshooting](#troubleshooting)
  - [Links](#links)

---

## Overview

Caldera Music Headless is the headless Plex music player from the creator of Plexamp. It is a lightweight native daemon with gapless playback, SweetFades, loudness leveling, FLAC/ALAC/WAV/AIFF/DSD playback, bit-perfect output, multi-room sync, and control from Plexamp/Plex.

The installer targets:

- **Raspberry Pi OS Trixie (Debian 13)**
- **64-bit recommended** (Caldera also supports armv7 on Pi 2/3)
- Raspberry Pi 3 / 4 / 5
- No DietPi support currently

It installs Caldera as a **user systemd service** with linger enabled, so it runs at boot and after logout.

---

## Supported audio outputs

The installer writes managed settings under `[all]` in `/boot/firmware/config.txt` and disables onboard/HDMI audio for HAT/USB setups unless HDMI audio is selected.

Automatic detection checks:
1. HAT EEPROM (`/proc/device-tree/hat/*`)
2. Existing audio overlay in `config.txt`
3. Active ALSA card from `aplay -l`
4. Register-level I2C probes for known chips
5. USB audio devices from `aplay -l`

### HiFiBerry HATs

| Card / family | Overlay |
|---|---|
| DAC / DAC+ Light / DAC Zero / MiniAmp / BeoCreate / DAC+ RTC | `dtoverlay=hifiberry-dac` |
| DAC+ Standard / Amp2 / Amp4 | `dtoverlay=hifiberry-dacplus-std` |
| DAC+ Pro / DAC2 Pro / DAC2 Pro XLR | `dtoverlay=hifiberry-dacplus-pro` |
| DAC2 HD | `dtoverlay=hifiberry-dacplushd` |
| DAC+ ADC | `dtoverlay=hifiberry-dacplusadc` |
| DAC+ ADC PRO / DAC2 ADC Pro | `dtoverlay=hifiberry-dacplusadcpro` |
| DAC+ DSP | `dtoverlay=hifiberry-dacplusdsp` |
| DAC8x / Studio DAC8x (Pi 5 only) | `dtoverlay=hifiberry-dac8x` |
| Studio DAC8x PRO (Pi 5 only) | `dtoverlay=hifiberry-studio-dac8x-pro` |
| Digi / Digi+ / Digi2 Standard | `dtoverlay=hifiberry-digi` |
| Digi+ Pro / Digi2 Pro | `dtoverlay=hifiberry-digi-pro` |
| Studio Digi I/O / AES | `dtoverlay=hifiberry-studio-digi` |
| Amp / Amp+ | `dtoverlay=hifiberry-amp` |
| Amp3 | `dtoverlay=hifiberry-amp3` |
| Amp4 Pro | `dtoverlay=hifiberry-amp4pro` |
| Amp100 | `dtoverlay=hifiberry-amp100` |

Notes:
- ADC / ADC8x boards are input-only and are not included in the playback menu.
- For Linux kernels >= 6.1.77, use `hifiberry-dacplus-std` for DAC+ Standard/Amp2/Amp4 and `hifiberry-dacplus-pro` for DAC+ Pro/DAC2 Pro/DAC2 Pro XLR. The old `hifiberry-dacplus` overlay is legacy.
- Some HiFiBerry cards with EEPROM may need `force_eeprom_read=0` in `config.txt` if the EEPROM contents conflict with the current kernel overlay. This is not a general fix for onboard audio.

Official site: <https://www.hifiberry.com>

### Allo / InnoMaker HATs

These are combined in the installer because most InnoMaker boards reuse Allo drivers.

| Card / family | Overlay |
|---|---|
| Allo Piano HIFI DAC | `dtoverlay=allo-piano-dac-pcm512x-audio` |
| Allo Piano 2.1 HIFI DAC | `dtoverlay=allo-piano-dac-plus-pcm512x-audio` |
| Allo Boss / Mini Boss / InnoMaker HiFi DAC HAT / HiFi DAC Mini | `dtoverlay=allo-boss-dac-pcm512x-audio` |
| Allo DigiOne / DigiOne Signature / InnoMaker Digi One | `dtoverlay=allo-digione` |
| Allo Boss2 Player | `dtoverlay=allo-boss2-dac-audio` |
| Allo Katana DAC / InnoMaker HiFi DAC PRO | `dtoverlay=allo-katana-dac-audio` |
| InnoMaker HiFi AMP HAT (TAS5713) | `dtoverlay=hifiberry-amp` |
| InnoMaker HiFi AMP PRO / AMP PRO MINI (MA12070P) | `dtoverlay=merus-amp` |

Allo: <https://www.allo.com>  
InnoMaker: <https://www.inno-maker.com>

### JustBoom HATs

| Card / family | Overlay |
|---|---|
| JustBoom DAC HAT / DAC Zero / Amp HAT / Amp Zero | `dtoverlay=justboom-dac` |
| JustBoom Digi HAT / Digi Zero | `dtoverlay=justboom-digi` |
| JustBoom DAC + Digi combined | `dtoverlay=justboom-both` |

JustBoom boards are largely discontinued but remain supported by the Raspberry Pi kernel.

### Audiophonics HATs

| Card / family | Overlay |
|---|---|
| Audiophonics I-SABRE Q2M (ES9028Q2M / ES9038Q2M / Kali Edition / EVO-SABRE) | `dtoverlay=i-sabre-q2m` |

Audiophonics: <https://www.audiophonics.fr>

### HDMI audio

Select **HDMI Audio** to enable:

```text
dtparam=audio=off
dtoverlay=vc4-kms-v3d
hdmi_force_hotplug=1
hdmi_drive=2
hdmi_force_edid_audio=1
```

Caldera can use the HDMI ALSA device (for example `hdmi:CARD=vc4hdmi0,DEV=0`), but the sample rate is limited by the connected display/receiver EDID; HAT or USB is preferable for bit-perfect high-resolution playback.

### USB audio

Select **USB Audio Dongle**. The script detects the USB card from `aplay -l`, extracts the ALSA card ID (for example `AUDIO` from `card 0: AUDIO [SMSL USB AUDIO]`), and creates `/etc/asound.conf` mapping ALSA `default` to that card.

A USB DAC normally appears without a device-tree overlay; the installer still disables onboard/HDMI audio so the USB DAC is the only card.

---

## Hardware notes

Audio boards and supported overlays are listed under [Supported audio outputs](#supported-audio-outputs). The notes below are illustrative; use whatever hardware fits your setup.

### Power supply

- A clean 5V supply is worthwhile for USB DACs and HATs powered from the Pi rail.
- The official Raspberry Pi 5 27W USB-C supply is fine for most setups.
- With a well-isolated external DAC, PSU differences are usually much less audible than noise/isolation issues in the DAC itself.

Official PSU: <https://www.raspberrypi.com/products/27w-power-supply/>

### Case and cooling

- A fanless aluminum case is fine for audio playback. Use a case with room for your HAT and ensure the Pi is not thermally throttling.
- For Pi 5, cases with NVMe support (for example Argon NEO 5 M.2) are available if you want local storage.

### IR / GPIO

IR remotes and GPIO accessories are not part of this installer. If you use an IR receiver, follow your HAT/kernel overlay documentation and make sure it does not conflict with the audio HAT. Check your HAT manufacturer’s GPIO usage documentation before connecting extra devices.

---

## Installation

See [README.md](README.md) for Raspberry Pi Imager screenshots, installer commands, and script options.

Summary:
1. Flash **Raspberry Pi OS Lite (64-bit)** Trixie and set hostname, user, SSH, and optional Wi-Fi/country in Raspberry Pi Imager.
2. Copy `install_Caldera_pi.sh` to the Pi and run it with `sudo bash`.

---

## Files and paths

| Item | Path |
|---|---|
| Caldera install | `~/caldera-music/` |
| Caldera binary wrapper | `~/caldera-music/caldera-music` |
| Actual binary | `~/caldera-music/bin/caldera-music` |
| `caldera-music` on PATH | `/usr/local/bin/caldera-music` |
| Caldera preferences | `~/.config/caldera-music/preferences.json` |
| Caldera cache | `~/.cache/caldera-music/` |
| Caldera user service | `~/.config/systemd/user/caldera-music.service` |
| AirPlay config | `/etc/shairport-sync.conf` |
| AirPlay build binaries | `/usr/local/bin/shairport-sync`, `/usr/local/bin/nqptp` |
| Audio config | `/boot/firmware/config.txt` |
| USB ALSA default | `/etc/asound.conf` |
| MOTD | `/etc/update-motd.d/20-logo` |
| NOPASSWD sudoers drop-in | `/etc/sudoers.d/010_caldera-nopasswd` |
| CPU governor override | `/etc/udev/rules.d/60-ondemand-governor.rules` |

Backups created by the installer use the `.orig` suffix, for example:
- `/boot/firmware/config.txt.orig`
- `/etc/asound.conf.orig`
- `/etc/shairport-sync.conf.orig`
- `~/.config/caldera-music/preferences.json.orig`

---

## Service and command reference

Caldera runs as a user service:

```bash
systemctl --user status caldera-music.service
systemctl --user restart caldera-music.service
systemctl --user stop caldera-music.service
systemctl --user start caldera-music.service
journalctl --user -u caldera-music.service -f
```

Linger keeps the user service running at boot and after logout:

```bash
sudo loginctl enable-linger "$USER"
```

Caldera CLI:

```bash
caldera-music --prefs
caldera-music --get companion.clientName
caldera-music --set audio.sampleRate=0
caldera-music --list-devices
caldera-music --device 'hw:CARD=AUDIO,DEV=0'
caldera-music --login --player-name "Living Room" --device default
```

AirPlay services (when installed):

```bash
systemctl status nqptp.service shairport-sync.service
systemctl restart shairport-sync.service
```

---

## Player name and AirPlay name

On a re-run, the installer asks once for the **Player/device name** and shows the current Caldera and AirPlay names as reference. It applies the same name to:

- Caldera: `companion.clientName`
- AirPlay: `/etc/shairport-sync.conf` `general.name`

Changing the name updates the preference and restarts the relevant services as needed.

---

## Update channels and upgrades

Caldera channels:

- **stable** — released builds (for example `1.1.0`)
- **beta** — newest build across both stable and beta lanes (for example `1.2.0-beta.x`)

The chosen channel is stored as `update.channel` in `~/.config/caldera-music/preferences.json`. Caldera’s auto-updater and `upgrade.sh` follow that setting. Stable auto-updates do not replace a newer beta build with an older stable release; the next stable update is a newer stable release derived from the current beta line.

On re-run, the installer shows the installed build, future channel, latest stable, and latest beta, and offers:

```text
Choose an action:
  1) Keep current installation and future channel unchanged
  2) Keep current installation; set future channel to stable
  3) Keep current installation; set future channel to beta
  4) Install/update stable <version> now (channel -> stable)
  5) Install/update beta <version> now (channel -> beta)
  6) Install a particular Caldera version (future channel stays current)
```

Options 2 and 3 only change `update.channel`; they do not reinstall or downgrade the current build. Option 4/5 install now and are marked `[DOWNGRADE]` if the target is older than the installed build. Option 6 prompts for a specific version (e.g. `1.2.1` or `1.2.0-beta.35`) and passes `--version` to the official Caldera installer while keeping the current future channel. To switch channels immediately, pass `--stable` or `--beta` or choose options 4/5.

---

## Bit-perfect preset

The installer applies:

```text
audio.sampleRate=0        # match source rate
audio.masterVolume=100    # full-scale digital output
player.loudnessLeveling=no
player.sweetFades=no
```

On Caldera 1.2+/beta, where supported, it also disables the DSP defaults:

```text
audio.dither=no
audio.limiter=no
```

`audio.masterVolume=100` is full-scale output. Control volume on your amplifier/DAC, or accept that software volume changes are not bit-perfect.

For hardware DACs with a real ALSA playback mixer, set playback controls to **0 dB / 100%** in `alsamixer` and save:

```bash
sudo alsactl store
```

Flat USB DACs and S/PDIF cards without playback mixer controls need no 0 dB step; the installer checks and reports this automatically.

---

## Web UI and settings

- **Caldera 1.2 beta+** includes `share/plexamp-web` and serves the Plexamp web app on port `32500`:
  ```text
  http://<hostname>:32500/
  http://<pi-ip>:32500/
  ```
- **Caldera stable 1.1.x** does not bundle the web app; port `32500` returns `404 File Not Found`. Control it from Plexamp/Plex or use the CLI.
- Settings can be adjusted from Plexamp’s player/multiroom settings where exposed, or by CLI:
  ```bash
  caldera-music --prefs
  caldera-music --set audio.masterVolume=100
  caldera-music --set companion.clientName=MyPlayer
  ```
- The installer prints the Web UI URL in the final summary and MOTD when `share/plexamp-web/index.html` exists.

---

## AirPlay / AirPlay 2

Trixie’s apt `shairport-sync` package is **classic AirPlay only** (and Trixie has no `nqptp` package). Real AirPlay 2 requires building:

- `nqptp` (latest upstream release)
- `shairport-sync` with `--with-airplay-2`

The installer can do this when you opt in or pass `--airplay`. Compilation is typically 5–10 minutes on Pi 4/5 (longer on Pi 3). On re-runs it checks upstream release tags and offers an upgrade.

Configuration written to `/etc/shairport-sync.conf`:

```text
general =
{
    name = "<shared player name>";
    service_type = "airplay2";
};

alsa =
{
    output_device = "default";
};
```

Notes:
- AirPlay works over **Ethernet** as well as Wi-Fi. Disabling onboard Wi-Fi/BT does not break AirPlay on a wired Pi.
- AirPlay 2 is limited to 44.1/48 kHz sources; it is not hi-res 96/192 kHz.
- Caldera stable and AirPlay share the same DAC sequentially. With Caldera stable, wait about 5 seconds after stopping Caldera playback before starting AirPlay, and stop AirPlay before starting Caldera playback.
- Caldera 1.2 beta includes `calderactl` and audio device hooks (`audio.hooks.preAcquire` / `postRelease`) that can be used for automatic handoff; the installer does not configure automatic handoff automatically. The services can still be used manually as above.

---

## Audio enhancement options

The installer section **“Possible Audio Enhancement Tricks”** is optional and only applies when you opt in.

### Wi-Fi / Bluetooth disable

- On Pi 5: `dtoverlay=disable-wifi-pi5` and `dtoverlay=disable-bt-pi5`
- On older Pis: `dtoverlay=disable-wifi` and `dtoverlay=disable-bt`
- Re-enabling removes the managed lines.
- Only recommended on wired Ethernet. If the Pi’s active default route is Wi-Fi, the script warns that disabling Wi-Fi disconnects the Pi and breaks AirPlay/remote control.

### CPU governor powersave

- Raspberry Pi OS Trixie sets the default `ondemand` governor with `/usr/lib/udev/rules.d/60-ondemand-governor.rules`.
- The script can override it with `/etc/udev/rules.d/60-ondemand-governor.rules` setting `powersave`, and can later restore the previous override or remove it to restore `ondemand`.
- `powersave` is checked against `scaling_available_governors` before being offered.
- These are empirical/subjective tweaks; audible effects vary by hardware. They are primarily aimed at Pi 5 USB/HAT setups.

---

## Backups and idempotency

- First run backs up `/boot/firmware/config.txt` to `/boot/firmware/config.txt.orig`.
- Existing files changed by the script (for example `/etc/asound.conf`, `/etc/shairport-sync.conf`, `/etc/hosts`, `/etc/hostname`, `/etc/update-motd.d/20-logo`, CPU governor override) are backed up once to `<file>.orig` before first modification.
- `.orig` backups are never overwritten.
- `config.txt` uses managed blocks (`# >>> caldera-audio ...`) so re-runs update rather than duplicate.
- Re-running the script is safe; answer `n` to sections you do not want to change.

---

## Troubleshooting

### `caldera-music: command not found`

The installer creates `/usr/local/bin/caldera-music`. Re-run the installer, or use the full path:

```bash
~/caldera-music/caldera-music --list-devices
```

### `--list-devices` shows `Device or resource busy`

The running service holds the DAC. Stop/start it while listing:

```bash
systemctl --user stop caldera-music
caldera-music --list-devices
systemctl --user start caldera-music
```

### No sound / card not listed after sound configuration

Reboot after `config.txt` changes:

```bash
sudo reboot
aplay -l
caldera-music --list-devices
```

Check the selected overlay matches the exact board. For HiFiBerry Digi/Digi+/Digi2 Standard use `hifiberry-digi`; for Digi+ Pro/Digi2 Pro use `hifiberry-digi-pro`.

### Plex login / PIN

```bash
caldera-music --login --player-name "Living Room" --device default
```

Go to <https://plex.tv/link> and enter the PIN. The script normally performs this once during install and checks the saved token before printing manual login instructions.

### AirPlay not appearing

Check services and network:

```bash
systemctl status nqptp.service shairport-sync.service
shairport-sync -V   # should include AirPlay2
```

Verify the sender and Pi are on the same network/subnet, multicast/mDNS is allowed, and UDP ports 319/320 are free (nqptp requires exclusive access). AirPlay over Ethernet works with onboard Wi-Fi disabled.

### HAT detection / false detection

The installer checks HAT EEPROM, existing `config.txt` overlay, active ALSA card, and register-level I2C signatures. A bare I2C address is not used to guess DAC2 HD (DAC2 HD uses PLL `0x62` / DAC `0x4c`; `0x60` is BeoCreate). If automatic detection is uncertain, trust the overlay you selected and verify with `aplay -l`.

For hardware mixer / `alsactl store` guidance, see [Bit-perfect preset](#bit-perfect-preset). For Web UI 404 guidance, see [Web UI and settings](#web-ui-and-settings).

---

## Links

- Caldera Music Headless: <https://caldera.homes/music/headless/>
- Caldera install script: <https://releases.caldera.homes/music/headless/install.sh>
- Caldera release notes: <https://forums.plex.tv/t/caldera-music-release-notes/939620>
- Raspberry Pi config.txt documentation: <https://www.raspberrypi.com/documentation/computers/config_txt.html>
- Raspberry Pi Imager: <https://www.raspberrypi.com/software/>
- Raspberry Pi Linux overlays README: <https://github.com/raspberrypi/linux/blob/rpi-6.18.y/arch/arm/boot/dts/overlays/README>
- HiFiBerry: <https://www.hifiberry.com>
- Allo: <https://www.allo.com>
- InnoMaker: <https://www.inno-maker.com>
- Audiophonics: <https://www.audiophonics.fr>
- shairport-sync: <https://github.com/mikebrady/shairport-sync>
- nqptp: <https://github.com/mikebrady/nqptp>
- Verox (formerly RoPieee): <https://verox.audio/>
