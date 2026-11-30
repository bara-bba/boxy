# boxy

![boxy](assets/boxy-splash.jpg)

**boxy** is an open-source media box: a Raspberry Pi 5 (2 GB) running Kodi.
1080p over HDMI, with Jellyfin, YouTube, Spotify (inside Kodi), live Italian TV
(IPTV) and AirPlay audio. It's controlled with an Apple Siri Remote, the
projector/TV remote (HDMI-CEC), a phone, or a browser.

This repo documents what was actually built and holds everything needed to
rebuild it:

| | |
|---|---|
| [`scr/provision-pi5.sh`](scr/provision-pi5.sh) | rebuild the whole stack on a stock Pi OS Lite |
| [`scr/kodi-patches/`](scr/kodi-patches) | the boxy overlay: skin, add-on patches, helper services |
| [`scr/kodi_siri_bridge.py`](scr/kodi_siri_bridge.py) | Siri Remote → Kodi bridge, battery alerts, AirPlay/Kodi audio arbitration |
| [`stp/`](stp) | STEP files of the 3D-printed case |
| [`plan.md`](plan.md) | original design notes (historical, written for the Pi 3) |

> **Config:** values shown as `<PLACEHOLDER>` (IPs, Wi-Fi SSID, Kodi password,
> remote MAC) are your own. Copy [`.env.example`](.env.example) to `.env`
> (gitignored) and fill them in; the scripts read them from there.

> **Provisioning gaps.** Most of the setup is in `provision-pi5.sh`. Still done
> by hand on a rebuild:
> - `bt-fix.service` (RTL8761BU dongle boot-race fix, see [Siri Remote](#siri-remote-a2854))
> - installing `plugin.audio.spotify` and pairing it once
> - YouTube API keys + OAuth sign-in, Jellyfin login, Jellyseerr API key (interactive by design)
> - `systemd-logind` power-key config (see [Power button](#power-button))

---

## Hardware

| Part | Detail |
|---|---|
| Board | Raspberry Pi 5 (2 GB), active cooling (Noctua 5 V fan) |
| Network | Onboard Wi-Fi, or wired |
| Bluetooth | ASUS USB-BT500 (Realtek **RTL8761BU**). The onboard Pi 5 Bluetooth **cannot bond with the Siri Remote at all** (see below), so it is disabled and the dongle is the only adapter |
| Storage / PSU | microSD, official 27 W USB-C PSU |
| Output | HDMI 1080p60 to a projector (HY300 Pro, Android TV) with Bluetooth audio out to an amplifier |
| Power button | Arcade (momentary) switch on the Pi 5's dedicated 2-pin power header |

### Case

A 3D-printed enclosure that holds the board, the fan, the arcade power button
and the Siri Remote (parked on top of the board). STEP files are in
[`stp/`](stp).

![boxy case](docs/screenshots/case.png)

### Power button
The Pi 5 has a **dedicated power-button header** wired into the board's PMIC, so
no GPIO overlay is needed. It shows up to Linux as a normal input device and is
handled by `systemd-logind`:

```bash
# /etc/systemd/logind.conf
HandlePowerKey=poweroff          # short press: clean shutdown
HandlePowerKeyLongPress=reboot   # long press (~4s+): force reboot if Kodi/UI is hung
```
```bash
sudo systemctl restart systemd-logind   # apply without a reboot
```
- **Press while off** → powers the board on (handled by the PMIC, no OS involvement).
- **Short press while running** → clean shutdown.
- **Long press while running** → reboot via systemd (works if the OS is alive but Kodi is hung).
- **Hold ~10 s+** → hardware-level forced power-off, independent of the OS.

## Access

- **SSH:** `ssh -i ~/.ssh/ombx_pi barbara@<PI_IP>` (key auth only, non-default key). Passwordless sudo.
- **Kodi web interface:** `http://<PI_IP>:8080`
- **Browser screen + remote:** `http://<PI_IP>:8090`, see [Browser screen](#browser-screen--remote).
- **Login:** both pages and the Siri bridge use one Kodi web login, kept in
  `/etc/boxy/kodi-web.conf`. Change it with
  `ssh -t … sudo boxy-set-kodi-login` (restarts Kodi: it stops it, edits the
  settings file, starts it; see the note under [Known limitations](#known-limitations)).

---

## Software

### Base
- Raspberry Pi OS Lite / **Debian 13 (trixie)**, aarch64, kernel 6.18. zram swap is active out of the box.
- **Kodi 21.3 "Omega"**, headless on **GBM/DRM** (no X11/Wayland), 1080p60, started by `kodi.service`. HDMI-CEC works.
- Boot splash: `boxy-splash.service` paints the boxy image on the framebuffer before systemd starts; kernel log, cursor and the skin's startup overlay are removed.

### Skin: Arctic Fuse 3
`skin.arctic.fuse.3` (jurialmunkey repo), patched with full-file overlays from
[`scr/kodi-patches/skin/`](scr/kodi-patches/skin). The patches are
version-specific: keep add-on auto-update **off** for Arctic Fuse 3, YouTube,
Spotify and TMDb Helper.

**Header** (right side, left to right): Siri Remote battery, CPU temperature,
clock, network status.
- **Battery:** Apple-style outline with a level fill: green, yellow at ≤20 %,
  red at ≤10 %; green with a charging bolt while charging.
- **Network:** one exclusive icon, Wi-Fi, Ethernet or offline, kept current by the
  [network watchdog](#network-watchdog).

**Notifications** are a white pill, right-aligned over the header status bar. Battery
toasts use the same battery icon as the header.

**Home tabs:** three custom hubs built from the skin's own shortcut editor,
IPTV, YouTube and Spotify, described below. The Home row **Movies of the
month** is TMDb's weekly trending list (50 items); see [Requesting movies](#requesting-movies-jellyseerr).

### Jellyfin: `plugin.video.jellyfin`
- Add-on mode login; libraries added with *Add libraries*.
- **`syncDuringPlay = false`** is essential: a library sync during playback crashes the video pipeline.
- Full bitrate works fine on the Pi 5, no transcoding cap needed.
- **External subtitles:** Jellyfin names the stream `Stream.subrip`; Kodi picks its parser from the extension and
  fails with "Unable to create subtitle parser", so no subtitles show. `jellyfin/playutils.py` maps
  `subrip`/`webvtt`/`ssa` to `srt`/`vtt`/`ass`.
- **Next episode:** the **Up Next** add-on (`service.upnext`) shows a countdown near the end of an episode and plays
  the next one by itself (the Jellyfin add-on feeds it); no "Still there?" prompt (`playedInARow=0`).
- **Skip intro / credits** needs *media segments* from the Jellyfin server (Jellyfin 10.10+). The add-on shows a Skip
  button when the server has them; boxy's server has none yet (no segment provider such as Intro Skipper installed,
  and the files have no "Intro"/"Credits" chapters), so there is nothing to skip to.
- If playback fails with 401s, the add-on's token was revoked: restart its service, clear the stale token and log in again.

### Requesting movies (Jellyseerr)
Home → *Movies of the month* lists TMDb's trending movies. Movies you already
own play from Kodi; for the rest, a TMDb Helper player, **Request on
Jellyseerr** ([`seerr/`](scr/kodi-patches/seerr)), sends the request to
Jellyseerr (the API key lives in `/etc/boxy/jellyseerr.conf`, not in the repo).
No dialog, no other player offered.

### IPTV (live TV)
Channels come from [Dispatcharr](scr/setup-dispatcharr.sh) on the home server
into Kodi's PVR (`pvr.iptvsimple`), shown as a 7-per-row gallery of square tiles
with the channel name and the programme on now.

![IPTV tab](docs/screenshots/iptv.png)

- boxy builds its **own playlist** (`boxy-iptv-m3u.timer`, hourly) from Dispatcharr,
  with per-channel **direct-source overrides** ([`iptv-overrides.conf`](scr/kodi-patches/iptv/iptv-overrides.conf)).
  La7 plays straight from its stream through `inputstream.adaptive`, because
  Dispatcharr's ffmpeg loses audio sync after the ad breaks.
- During live TV the Siri Remote's **left/right** zap channels.

### YouTube: `plugin.video.youtube` 7.4.4
The tab is **Recommendations only**: a wall of 31 videos plus a white "Next page"
tile, 16:9 thumbnails. Clicking the tab itself opens YouTube search. Recommendations
are re-fetched when the hour changes.

![YouTube tab](docs/screenshots/youtube.png)

Google deprecated the add-on's shared API keys, so **every install needs its own
Google Cloud credentials**, all three of:
- an **API key**
- an **OAuth Client ID + Secret** (type *TVs and Limited Input devices*)
- **YouTube Data API v3 enabled** for the project

Enter them in the add-on's settings (`youtube.api.key` / `.id` / `.secret`; all
three or none, a partial set is silently ignored).

**Easy-to-miss step:** the OAuth consent screen must have your Google account under
**Test users** and a YouTube scope added, otherwise sign-in fails with `403:
access_denied` or "Invalid or disabled client". After changing credentials you
must Sign Out and Sign In again; old tokens are not invalidated automatically.

Sign-in is the standard device-code flow (approve at `google.com/device`, from a
phone or a PC).

boxy-specific behaviour ([`youtube/`](scr/kodi-patches/youtube)):
- **The login is never erased.** A failed token refresh (network outage) raises a
  normal error instead of wiping the refresh token.
- **Original soundtrack:** the add-on's `prefer_dub` / `prefer_auto_dub` features are off.
- **IPv6 is disabled on boxy** (`/etc/sysctl.d/99-boxy-noipv6.conf`): over IPv6 streams stalled every
  ~20 s; over IPv4 the same video plays for minutes with a full cache.
- The watchdog clears the add-on's caches after boot and after a network outage;
  otherwise it comes back with a stale "not logged in" page.

### Spotify: `plugin.audio.spotify` 1.3.14 (glk1001 fork)
An **in-Kodi Spotify browser and player**: you browse playlists in Kodi and it
plays through Kodi's own player (spotty as the audio backend). It is **not a
persistent Spotify Connect receiver**: "boxy" shows up as a device only during the
initial pairing.

![Spotify tab](docs/screenshots/spotify.png)

- The original `marcelveldt` add-on is dead on Kodi 21 (Python 2); use the
  **glk1001** fork (`https://glk1001.github.io`).
- No native aarch64 `spotty` binary ships; the armhf-musl static one runs fine under the Pi 5's 32-bit compat mode.
- Tab rows: *Made For You*, *New Releases*, *Playlists*, *Followed Artists*, all
  `widget_style: Square` (the default Landscape style shows the same placeholder
  fanart on every item).
- Boxy patches ([`spotify/`](scr/kodi-patches/spotify)): the pairing is kept (backup restore on a
  failed re-pair), 5-minute back-off on token errors, no modal pairing popup over other
  pages, and every row is cached and refreshed in the background (`boxy_snapshot.py`).

> **2 GB RAM is tight.** Nine plugin-backed rows at once reliably crashed the whole
> box. Keep row counts modest and add them one at a time, watching `free -h`.

> **Editor quirk:** hand-editing `skinvariables-shortcut-*.json` doesn't reliably
> take effect if the skin's widget editor was open. Edit the file, then open the
> in-Kodi editor fresh and save once to regenerate.

### AirPlay audio: shairport-sync
Always-on AirPlay audio as "boxy". The Pi 5's `vc4-hdmi` output only supports
`IEC958_SUBFRAME_LE`, so ALSA dmix can't mix: one process owns the device at a time.
`kodi_siri_bridge.py` stops `shairport-sync` while Kodi is actively playing and restarts
it once Kodi goes idle.

- Kodi's audio device must be **`ALSA:sysdefault:CARD=vc4hdmi0`**. The `hdmi:CARD=…`
  variant adds AES params vc4-hdmi rejects and silently falls back to a nonexistent
  headphone jack. The Pi 5 has *two* HDMI cards; never hardcode, auto-detect via the ELD `monitor_name`.
- `audiooutput.streamsilence` is a 1-minute keep-alive: `0` made every isolated UI click silent.

### Siri Remote (A2854)
- **The Pi 5's onboard Bluetooth cannot bond with this remote.** A raw `btmon` capture
  shows it connects, then drops ~100 ms later with zero SMP frames. Fixed by disabling
  onboard BT (`dtoverlay=disable-bt`) and using the RTL8761BU dongle, which bonds first try.
- **RTL8761BU boot race:** the dongle comes up with zero devices on a cold boot.
  `bt-fix.service` reloads `btusb`/`btrtl`, unblocks rfkill and powers the adapter on
  (live on boxy only, not yet in provisioning).
- **Bridge:** [`kodi_siri_bridge.py`](scr/kodi_siri_bridge.py), run by
  `kodi-siri-bridge.service`. Reads `btmon`, drives Kodi over JSON-RPC, context-aware
  (menus, video, live TV).
- **Never cycle a fresh BT bond.** The bridge's re-arm once destroyed a just-created
  bond: the remote kept its keys, BlueZ lost its own, unrecoverable without resetting
  the remote. Guarded now (`BOND_SETTLE_SECS=300`).

**Button map**
- Menus: d-pad navigate · centre select · Back back · ⏯ play/pause · vol ± · Menu → Home · Power → CEC TV on/off.
- Video: d-pad **seeks** · centre opens the OSD · Back stops · ⏯ pauses.
- Live TV: **left/right change channel**.

**Battery:** polled into the header; toasts at **20 %** and **10 %**, suppressed while
the remote is charging (rising level). The last known level stays in the header.

*Simulated alerts (older toast design):*

![Battery low](docs/screenshots/bat_low.png)
![Battery critical](docs/screenshots/bat_crit.png)

### Browser screen + remote
`boxy-screen.service` serves `http://<PI_IP>:8090`: a **live view of Kodi's screen**
(a KMS capture of the GUI plane, streamed as MJPEG at 4 fps, only while a browser is
open) with remote buttons and keyboard control (arrows, Enter, Backspace/Esc, Space,
`h` home, `c` menu, `i` info, `+`/`-` volume). Fullscreen video is on a separate
hardware plane and is not captured; menus and the OSD are. It uses the Kodi web login.

### Projector helper
The projector (HY300 Pro, Android TV) is reached over **ADB on Wi-Fi**
(`boxy-projector.service`, runs as the user whose ADB key the projector trusts). Its
CEC ignores "active source", so ADB starts its HDMI viewer app instead:
- When the projector turns on (back on the network and awake), it is switched to HDMI once.
- Projectivy Launcher is the projector's home screen; its HDMI tile is redirected to the vendor HDMI viewer.
- boxy boots with the HDMI port **forced on using the projector's own EDID**
  ([`boxy-projector-edid.bin`](scr/kodi-patches/projector/boxy-projector-edid.bin)), so Kodi keeps
  drawing (and the browser view keeps working) while the projector is off.

CEC can put the projector in standby, but it cannot wake it; a future IR blaster would.

**Launcher wallpapers:** `boxy-wallpapers.timer` (daily, plus on every projector power-on) syncs the
images of a read-only NFS folder on the NAS to the projector's `Pictures/boxy-wallpapers` over ADB.
Images are scaled/cropped to 1920×1080 first; images removed from the NAS folder are removed from the
projector, and an empty or unreachable source never wipes it. Configure `WALLPAPER_NAS` in
`/etc/boxy/wallpapers.conf` ([example](scr/kodi-patches/wallpapers/wallpapers.conf.example)), then once
in Projectivy pick the folder: Settings → Background → user folder → *Pick folder*.

### Network watchdog
`boxy-netwatch.timer` (every 20 s) publishes the network type to the header and escalates
when the gateway stops answering: toggle Wi-Fi → restart NetworkManager → reboot (at most
once every 6 hours). The Wi-Fi SSID must be **WPA2-only**; the router's WPA2/WPA3
transition mode broke association.

### Backups
`boxy-backup.timer` (Sundays 04:00) backs up logins and settings to a dedicated NFS share
on the NAS (mounted only during the run, restricted to boxy's IP, keeps the last 6), with
the SD card as fallback.

---

## Boxy customisations (`scr/kodi-patches/`)

Applied by `provision-pi5.sh` as full-file overlays.

| Folder | What it does |
|---|---|
| `skin/` | header, notification pill, battery/network icons, IPTV / YouTube / Spotify hubs |
| `skinvariables/` | hub rows and the Home "Movies of the month" row |
| `youtube/`, `spotify/`, `tmdbhelper/`, `jellyfin/` | add-on patches (YouTube login kept, Spotify caching, Jellyfin subtitles, no TMDb startup crash) |
| `seerr/` | "Request on Jellyseerr" player |
| `iptv/` | own playlist builder + direct-source overrides |
| `network/`, `backup/`, `boot/` | watchdog, NAS backup, boot splash |
| `projector/`, `wallpapers/`, `screen/` | projector helper, launcher wallpaper sync, browser screen page, login tool |

## Services
```bash
systemctl status kodi kodi-siri-bridge shairport-sync bt-fix avahi-daemon \
  boxy-screen boxy-projector boxy-netwatch.timer boxy-backup.timer boxy-iptv-m3u.timer
```
- `kodi.service`: Kodi (GBM), autostart.
- `kodi-siri-bridge.service`: the remote bridge + AirPlay/Kodi audio arbitration.
- `bt-fix.service`: boot fix for the RTL8761BU dongle (**not in provisioning**).
- `avahi-daemon`: mDNS, needed for AirPlay discovery and Spotify's one-time pairing.

## Handy commands
```bash
tail -f ~/.kodi/temp/kodi.log                          # Kodi log
sudo systemctl restart kodi                             # clean Kodi restart (settings only persist on a clean exit)
sudo modprobe -r btusb btrtl && sudo modprobe btusb     # revive the BT dongle if bt-fix.service didn't run
free -h                                                  # check memory before adding more widget rows
```

## Known limitations
- **Projector audio dies after any HDMI re-init on boxy** (reboot, Kodi restart): boxy keeps
  sending audio, and only a projector power-cycle brings it back. Avoid restarting Kodi casually.
- **Never change Kodi's web login on a running Kodi.** It deadlocks Kodi's web server, so
  `boxy-set-kodi-login` stops Kodi first.
- **2 GB RAM is tight** with Kodi + Arctic Fuse + TMDb Helper + Jellyfin + Spotify + YouTube.
- **HDMI audio is shared** between Kodi and AirPlay: one at a time.
- **YouTube:** Google rejects the add-on's TV clients ("page needs to be reloaded") and falls back to a
  throttled client; IPv6 made it far worse (see above). 7.4.4 is the latest upstream.
- Kodi logs thousands of failed ALSA opens while the projector is off.

## History
boxy began as "open-media", a Raspberry Pi 3 build (1 GB, USB Wi-Fi/BT dongles, GPIO power
button), and moved to the Pi 5 in August 2026. The Pi 3 is retired; its workarounds
(bitrate caps, zram and swappiness tweaks, Estuary fallback skin) were dropped rather than kept as dead weight.
