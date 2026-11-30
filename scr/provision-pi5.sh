#!/usr/bin/env bash
# =============================================================================
# boxy — provisioning script
# Rebuilds the whole media-box stack on a FRESH Raspberry Pi OS Lite install.
# Target: Raspberry Pi 5 (uses onboard WiFi/BT — no USB dongles / bt-fix needed).
# Also works on Pi 3/4, but on those keep the USB dongles + see notes at the end.
#
# WHAT IT DOES (unattended):
#   - system update, installs Kodi + add-on tooling, shairport-sync
#   - Kodi runs headless on GBM/DRM, autostarts via systemd (kodi.service)
#   - installs add-ons: Jellyfin, YouTube, Arctic Fuse 3 (+ all dependencies)
#   - sets Arctic Fuse 3 as the skin, adds the top-bar remote-battery indicator
#   - installs the Siri Remote -> Kodi bridge (+ systemd service)
#   - configures shairport-sync as "boxy"
#   - applies the boxy overlay in scr/kodi-patches (hubs, YouTube/Spotify/TMDb, boot splash)
#
# STILL MANUAL AFTERWARDS (interactive, can't be scripted):
#   - Jellyfin: launch add-on -> log in -> Add libraries
#   - YouTube:  launch add-on -> sign in at google.com/device
#   - Siri Remote: pair it (see PAIRING note at the bottom)
#   - Check that DNS resolves the internal Jellyfin name (see NETWORK note)
#
# USAGE:  copy to the Pi, then:  sudo bash provision-pi5.sh
# =============================================================================
set -euo pipefail

# Load config from .env (copy .env.example -> .env and fill it in).
# Looks next to this script and one level up (repo root).
for _envf in "$(dirname "$0")/.env" "$(dirname "$0")/../.env"; do
  if [ -f "$_envf" ]; then set -a; . "$_envf"; set +a; break; fi
done

USER_NAME="${SUDO_USER:-${SSH_USER:-pi}}"
USER_HOME="$(getent passwd "$USER_NAME" | cut -d: -f6)"
KODI_ADDONS="$USER_HOME/.kodi/addons"
KODI_USERDATA="$USER_HOME/.kodi/userdata"
WEB_USER="${KODI_WEB_USER:-kodi}"; WEB_PASS="${KODI_WEB_PASS:-changeme}"
JELLYFIN_SERVER="${JELLYFIN_URL:-https://jellyfin.example.com}"
AIRPLAY_NAME="${DEVICE_NAME:-boxy}"

say(){ echo -e "\n\033[1;36m== $* ==\033[0m"; }
krpc(){ curl -s --user "$WEB_USER:$WEB_PASS" -H 'Content-Type: application/json' \
        -d "$1" http://localhost:8080/jsonrpc; }

# -----------------------------------------------------------------------------
say "1/9  System update + packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get -y install \
  kodi kodi-inputstream-adaptive kodi-inputstream-ffmpegdirect \
  kodi-eventclients-kodi-send kodi-pvr-iptvsimple \
  shairport-sync avahi-utils rfkill evtest \
  bluez libopus0 ffmpeg python3-venv git curl nfs-common

# NOTE: Spotify is the in-Kodi plugin.audio.spotify addon (glk1001 fork),
# installed manually. See the README "Spotify" section.

# -----------------------------------------------------------------------------
say "2/9  Kodi autostart service (GBM/DRM, 1080p)"
systemctl disable --now getty@tty1.service 2>/dev/null || true
cat > /etc/systemd/system/kodi.service <<EOF
[Unit]
Description=Kodi Media Center (standalone, GBM/DRM)
After=systemd-user-sessions.service network-online.target sound.target
Wants=network-online.target
[Service]
User=$USER_NAME
Group=$USER_NAME
SupplementaryGroups=input video render audio tty
PAMName=login
TTYPath=/dev/tty1
StandardInput=tty
StandardOutput=journal
StandardError=journal
ExecStart=/usr/bin/kodi-standalone
Restart=on-failure
RestartSec=5
TTYReset=yes
TTYVHangup=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable kodi.service

# Generate a first guisettings.xml, then enable webserver + unknown sources
say "3/9  First Kodi boot to generate settings"
systemctl start kodi.service
sleep 25
systemctl stop kodi.service
sleep 3
GS="$KODI_USERDATA/guisettings.xml"
sed -i 's#<setting id="services.webserver"[^>]*>false</setting>#<setting id="services.webserver" default="false">true</setting>#' "$GS"
sed -i 's#<setting id="services.webserverpassword"[^/]*/>#<setting id="services.webserverpassword" default="false">'"$WEB_PASS"'</setting>#' "$GS"
sed -i 's#<setting id="addons.unknownsources"[^>]*>false</setting>#<setting id="addons.unknownsources" default="false">true</setting>#' "$GS"
chown "$USER_NAME:$USER_NAME" "$GS"

# -----------------------------------------------------------------------------
say "4/9  Download add-ons (Jellyfin, YouTube, Arctic Fuse 3 + deps)"
# NOTE: versions below are a working snapshot (2026-07). Bump if newer exist.
TMP=/tmp/omx-addons; rm -rf "$TMP"; mkdir -p "$TMP"; cd "$TMP"
KODI_MIRROR=https://mirrors.kodi.tv/addons/omega
JF=https://kodi.jellyfin.org/py3
JM=https://raw.githubusercontent.com/jurialmunkey/repository.jurialmunkey/master/omega/zips
get(){ curl -fsSL -o "$2" "$1" && echo "  ok $2" || echo "  FAIL $1"; }

# Jellyfin add-on + deps
get "$JF/plugin.video.jellyfin/plugin.video.jellyfin-2.1.0+py3.zip" jf.zip
for a in script.module.requests-2.31.0 script.module.urllib3-2.2.3 \
         script.module.idna-3.10.0 script.module.chardet-5.1.0 \
         script.module.certifi-2023.5.7 script.module.six-1.16.0+matrix.1 \
         script.module.dateutil-2.8.2 script.module.addon.signals-0.0.6+matrix.1 \
         script.module.websocket-1.6.4 script.module.pysocks-1.7.0+matrix.1 \
         script.module.inputstreamhelper-0.8.5 script.module.qrcode-6.1.0+matrix.3; do
  id="${a%-*}"; get "$KODI_MIRROR/$id/$a.zip" "$a.zip"; done
# YouTube
get "$KODI_MIRROR/plugin.video.youtube/plugin.video.youtube-7.4.4.zip" yt.zip
# Up Next: "next episode" popup + autoplay (the Jellyfin add-on feeds it)
get "$KODI_MIRROR/service.upnext/service.upnext-1.3.0.zip" upnext.zip
# Arctic Fuse 3 + JM deps
get "$JM/skin.arctic.fuse.3/skin.arctic.fuse.3-3.2.14.zip" af.zip
for a in script.module.infotagger-0.0.8 script.module.jurialmunkey-0.2.35 \
         script.skinvariables-2.2.2 script.texturemaker-0.2.11 \
         plugin.video.themoviedb.helper-6.16.2 resource.font.robotocjksc-0.0.3; do
  id="${a%-*}"; get "$JM/$id/$a.zip" "$a.zip"; done
for a in resource.images.weathericons.white-0.0.6 resource.images.studios.coloured-0.0.24; do
  id="${a%-*}"; get "$KODI_MIRROR/$id/$a.zip" "$a.zip"; done
# Jellyfin repo add-on, URL-fixed to the live py3 mirror
curl -fsSL -o repo.zip https://kodi.jellyfin.org/py3/repository.jellyfin.kodi.zip

say "5/9  Extract add-ons into Kodi"
mkdir -p "$KODI_ADDONS"
for z in "$TMP"/*.zip; do python3 -c "import zipfile,sys;zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$z" "$KODI_ADDONS"; done
# fix the Jellyfin repo add-on URLs to the working location
sed -i 's#https://repo.jellyfin.org/releases/client/kodi#https://kodi.jellyfin.org/py3#g' \
  "$KODI_ADDONS/repository.jellyfin.kodi/addon.xml" 2>/dev/null || true
chown -R "$USER_NAME:$USER_NAME" "$KODI_ADDONS"

# -----------------------------------------------------------------------------
say "6/9  Start Kodi and enable add-ons"
systemctl start kodi.service
sleep 25
for a in script.module.requests script.module.urllib3 script.module.idna \
         script.module.chardet script.module.certifi script.module.six \
         script.module.dateutil script.module.addon.signals script.module.websocket \
         script.module.pysocks script.module.inputstreamhelper script.module.qrcode \
         script.module.infotagger script.module.jurialmunkey script.skinvariables \
         script.texturemaker resource.font.robotocjksc \
         resource.images.weathericons.white resource.images.studios.coloured \
         plugin.video.themoviedb.helper plugin.video.jellyfin plugin.video.youtube service.upnext \
         skin.arctic.fuse.3; do
  krpc '{"jsonrpc":"2.0","id":1,"method":"Addons.SetAddonEnabled","params":{"addonid":"'"$a"'","enabled":true}}' >/dev/null
  echo "  enabled $a"
done

# -----------------------------------------------------------------------------
say "7/9  Set Arctic Fuse 3 skin + battery indicator + Celsius"
systemctl stop kodi.service; sleep 3
sed -i 's#<setting id="lookandfeel.skin"[^>]*>skin.estuary</setting>#<setting id="lookandfeel.skin" default="false">skin.arctic.fuse.3</setting>#' "$GS"
# battery icon + % left of the clock in the header
FUR="$KODI_ADDONS/skin.arctic.fuse.3/1080i/Includes_Furniture.xml"
if [ -f "$FUR" ] && ! grep -q SiriRemoteBattery "$FUR"; then
python3 - "$FUR" <<'PY'
import sys
f=sys.argv[1]; s=open(f,encoding='utf-8').read()
i=s.index('$INFO[System.Time]$VAR[Furniture_Header_Right_Temperature')
start=s.rindex('<control type="label">',0,i); end=s.index('</control>',i)+len('</control>')
gl='''<control type="grouplist">
                <right>0</right><top>0</top><width>720</width><height>80</height>
                <align>right</align><orientation>horizontal</orientation><itemgap>12</itemgap>
                <control type="group"><width>46</width><height>80</height>
                    <visible>!String.IsEmpty(Window(Home).Property(SiriRemoteBatteryLevel))</visible>
                    <control type="image"><left>0</left><top>0</top><width>46</width><height>80</height>
                        <aspectratio aligny="center">keep</aspectratio>
                        <texture>$INFO[Window(Home).Property(SiriRemoteBatteryFill),special://skin/extras/icons/boxy_batt_,.png]</texture></control>
                    <control type="image"><left>0</left><top>0</top><width>46</width><height>80</height>
                        <aspectratio aligny="center">keep</aspectratio>
                        <texture>special://skin/extras/icons/boxy_batt_outline.png</texture>
                        <colordiffuse>$PARAM[textcolor]</colordiffuse></control>
                </control>
                <control type="image"><width>30</width><height>80</height>
                    <aspectratio aligny="center">keep</aspectratio>
                    <texture>special://skin/extras/icons/bolt.png</texture>
                    <colordiffuse>$PARAM[textcolor]</colordiffuse>
                    <visible>!String.IsEmpty(Window(Home).Property(SiriRemoteCharging))</visible></control>
                <control type="label"><width>auto</width><height>80</height>
                    <label>$INFO[Window(Home).Property(SiriRemoteBattery)]</label>
                    <aligny>center</aligny><textcolor>$PARAM[textcolor]</textcolor><font>font_midi_bold</font>
                    <visible>!String.IsEmpty(Window(Home).Property(SiriRemoteBattery))</visible></control>
                <control type="label"><width>auto</width><height>80</height>
                    <label>$INFO[System.Time]</label>
                    <aligny>center</aligny><textcolor>$PARAM[textcolor]</textcolor><font>font_midi_bold</font></control>
                <control type="image"><width>40</width><height>80</height>
                    <aspectratio aligny="center">keep</aspectratio>
                    <texture>special://skin/extras/icons/boxy_wifi.png</texture>
                    <colordiffuse>$PARAM[textcolor]</colordiffuse>
                    <visible>String.IsEqual(Window(Home).Property(NetType),wifi)</visible></control>
                <control type="image"><width>40</width><height>80</height>
                    <aspectratio aligny="center">keep</aspectratio>
                    <texture>special://skin/extras/icons/ethernet.png</texture>
                    <colordiffuse>$PARAM[textcolor]</colordiffuse>
                    <visible>String.IsEqual(Window(Home).Property(NetType),ethernet)</visible></control>
                <control type="image"><width>40</width><height>80</height>
                    <aspectratio aligny="center">keep</aspectratio>
                    <texture>special://skin/extras/icons/plug-circle-xmark.png</texture>
                    <colordiffuse>$PARAM[textcolor]</colordiffuse>
                    <visible>String.IsEqual(Window(Home).Property(NetType),down)</visible></control>
            </control>'''
s=s[:start]+gl+s[end:]
tv='<value condition="!Skin.HasSetting(Header.DisableWeather)">$INFO[Weather.Temperature]</value>\n    </variable>'
s=s.replace(tv, tv+'''

    <variable name="Furniture_BatteryIcon">
        <value condition="Integer.IsGreater(Window(Home).Property(SiriRemoteBatteryLevel),87)">special://skin/extras/icons/battery-full.png</value>
        <value condition="Integer.IsGreater(Window(Home).Property(SiriRemoteBatteryLevel),62)">special://skin/extras/icons/battery-three-quarters.png</value>
        <value condition="Integer.IsGreater(Window(Home).Property(SiriRemoteBatteryLevel),37)">special://skin/extras/icons/battery-half.png</value>
        <value condition="Integer.IsGreater(Window(Home).Property(SiriRemoteBatteryLevel),12)">special://skin/extras/icons/battery-quarter.png</value>
        <value>special://skin/extras/icons/battery-empty.png</value>
    </variable>''',1)
open(f,'w',encoding='utf-8').write(s)
print("  battery indicator added to skin")
PY
fi
# Celsius
sed -i 's#<setting id="locale.temperatureunit"[^>]*>[^<]*</setting>#<setting id="locale.temperatureunit" default="false">\xc2\xb0C</setting>#' "$GS"
# Italian audio + Italian subtitles preferred: Kodi turns subtitles on by itself when the audio
# isn't Italian (and leaves them off when it is)
for kv in "locale.audiolanguage=Italian" "locale.subtitlelanguage=Italian"; do
  k=${kv%%=*}; v=${kv#*=}
  if grep -q "<setting id=\"$k\"" "$GS"; then
    sed -i "s#<setting id=\"$k\"[^>]*>[^<]*</setting>#<setting id=\"$k\">$v</setting>#" "$GS"
  else
    sed -i "s#</settings>#    <setting id=\"$k\">$v</setting></settings>#" "$GS"
  fi
done
chown "$USER_NAME:$USER_NAME" "$GS"

# -----------------------------------------------------------------------------
say "8/9  shairport-sync (AirPlay, named '$AIRPLAY_NAME')"
# Detect the HDMI ALSA card. Pi 3/4 have one card named "vc4hdmi"; Pi 5 has
# two ("vc4hdmi0"/"vc4hdmi1", one per micro-HDMI port) — prefer whichever one
# actually has a display attached (non-empty ELD monitor_name), else just
# take the first vc4hdmi* card found.
HDMI_CARD=""
for f in /proc/asound/card*/eld*; do
  name=$(grep -m1 '^monitor_name' "$f" 2>/dev/null | awk '{$1="";print}' | xargs)
  [ -z "$name" ] && continue
  n=$(echo "$f" | sed -E 's#.*/card([0-9]+)/.*#\1#')
  HDMI_CARD=$(aplay -l | awk -v n="$n" '$0 ~ "^card "n":" {print; exit}' \
              | sed -E 's/^card [0-9]+: ([^ ]+).*/\1/')
  break
done
[ -z "$HDMI_CARD" ] && HDMI_CARD=$(aplay -l | grep -oE 'vc4hdmi[0-9]*' | head -1)
[ -z "$HDMI_CARD" ] && HDMI_CARD="vc4hdmi"
ALSA_DEVICE="plughw:CARD=${HDMI_CARD},DEV=0"
say "   using ALSA device: $ALSA_DEVICE"

# Edit shairport-sync's shipped config IN PLACE (its libconfig format
# rejects a second top-level "general"/"alsa" block, so appending an
# override group — the old approach — fails with "duplicate setting name").
# These sed patterns match the package's default commented-out lines, so
# they're safe to re-run (a no-op once already applied).
sed -i 's#^//\s*name = "%H";.*#\tname = "'"$AIRPLAY_NAME"'"; // set by provisioning#' /etc/shairport-sync.conf
sed -i '0,/^\/\/\s*output_backend = /{s#^//\s*output_backend = "alsa";.*#\toutput_backend = "alsa"; // set by provisioning#}' /etc/shairport-sync.conf
sed -i 's#^//\s*output_device = "default";.*#\toutput_device = "'"$ALSA_DEVICE"'"; // set by provisioning#' /etc/shairport-sync.conf
systemctl enable --now shairport-sync
systemctl restart shairport-sync || true

# -----------------------------------------------------------------------------
say "9/9  Siri Remote bridge"
BR="$USER_HOME/a2854-siri-remote-linux"
sudo -u "$USER_NAME" git clone --depth 1 https://github.com/henaxxx/a2854-siri-remote-linux.git "$BR" 2>/dev/null || true
# NOTE: the kodi_siri_bridge.py is shipped alongside this script — copy it in:
if [ -f "$(dirname "$0")/kodi_siri_bridge.py" ]; then
  cp "$(dirname "$0")/kodi_siri_bridge.py" "$BR/kodi_siri_bridge.py"
  chown "$USER_NAME:$USER_NAME" "$BR/kodi_siri_bridge.py"
fi
cat > /etc/systemd/system/kodi-siri-bridge.service <<EOF
[Unit]
Description=Siri Remote (A2854) -> Kodi bridge
After=bluetooth.service kodi.service network-online.target
[Service]
Type=simple
Environment=REMOTE_MAC=${REMOTE_MAC:-AA:BB:CC:DD:EE:FF}
Environment=KODI_WEB_USER=$WEB_USER
Environment=KODI_WEB_PASS=$WEB_PASS
ExecStart=/usr/bin/python3 $BR/kodi_siri_bridge.py
Restart=always
RestartSec=3
TimeoutStopSec=5
User=root
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable kodi-siri-bridge.service   # starts working once the remote is paired

# Arcade power button on GPIO3 (pin 5) + GND: press-while-off boots the Pi,
# press-while-running does a clean shutdown. Takes effect after a reboot.
CONFIG_TXT=/boot/firmware/config.txt
grep -q '^dtoverlay=gpio-shutdown' "$CONFIG_TXT" || echo 'dtoverlay=gpio-shutdown' >> "$CONFIG_TXT"

# Appliance-style boot: no rainbow test square, no scrolling kernel log, no
# blinking console cursor — the box goes from black straight to Kodi's splash.
grep -q '^disable_splash=1' "$CONFIG_TXT" || echo 'disable_splash=1' >> "$CONFIG_TXT"

# The Pi 5's onboard Broadcom BT connects to an Apple Siri Remote (A2854) but
# drops the link ~100ms later without a single SMP frame, so it can never bond.
# A Realtek RTL8761BU USB dongle pairs it first try. Disable the onboard radio
# so the dongle is the only adapter. (Harmless if you use no Siri Remote —
# comment out to keep onboard Bluetooth.)
grep -q '^dtoverlay=disable-bt' "$CONFIG_TXT" || echo 'dtoverlay=disable-bt' >> "$CONFIG_TXT"
CMDLINE=/boot/firmware/cmdline.txt
if [ -f "$CMDLINE" ]; then
  python3 - "$CMDLINE" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read().strip()
for flag in ("quiet", "loglevel=0", "logo.nologo",
             "vt.global_cursor_default=0", "splash"):
    if flag.split("=")[0] not in s:
        s += " " + flag
open(p, "w").write(s + "\n")
PY
fi

# -----------------------------------------------------------------------------
say "Boxy customisations (skin hubs, YouTube/Spotify/TMDb patches, boot splash)"
# Everything under scr/kodi-patches/ is a full-file overlay taken from the live
# box. The files are version-specific (Arctic Fuse 3, YouTube 7.x, glk1001
# Spotify fork 1.3.14): if an add-on updates it overwrites them, so keep
# add-on auto-update off for these four add-ons.
PATCHES="$(cd "$(dirname "$0")" && pwd)/kodi-patches"
put(){ # put <src> <dest-dir>   (skipped if the add-on isn't installed yet)
  if [ -d "$2" ]; then cp -f "$PATCHES/$1" "$2/" && echo "  patched $2/$(basename "$1")"
  else echo "  skip $1 ($2 not installed)"; fi
}
SKIN="$KODI_ADDONS/skin.arctic.fuse.3/1080i"
for f in Custom_1198_Dialog_Startup.xml Custom_1101_Hub.xml Custom_1102_Hub.xml Custom_1103_Hub.xml Includes_LiveTV.xml Includes_Hubs.xml Includes_Font.xml DialogNotification.xml script-jellyfin-skip.xml; do put skin/$f "$SKIN"; done
put skin/boxy_toast_pill.png "$KODI_ADDONS/skin.arctic.fuse.3/media/common"   # single-image toast pill
put skin/boxy_word.png "$KODI_ADDONS/skin.arctic.fuse.3/media/common"   # startup loading screen: outlined BOXY word
put skin/boxy_wifi.png "$KODI_ADDONS/skin.arctic.fuse.3/extras/icons"   # header network icon
mkdir -p "$KODI_ADDONS/skin.arctic.fuse.3/extras/icons" && cp -f "$PATCHES"/skin/battery/boxy_batt_*.png "$KODI_ADDONS/skin.arctic.fuse.3/extras/icons/"   # Apple-style battery
cp -f "$PATCHES"/skin/icons/boxy_*.png "$KODI_ADDONS/skin.arctic.fuse.3/extras/icons/"   # header glyphs cropped to their drawing
# header right side: replace the grouplist with the final layout (battery / chip / time / network)
[ -f "$FUR2" ] || FUR2="$KODI_ADDONS/skin.arctic.fuse.3/1080i/Includes_Furniture.xml"
[ -f "$FUR2" ] && python3 - "$FUR2" "$PATCHES/skin/header_block.xml" <<'PY'
import sys
p, b = sys.argv[1], sys.argv[2]
s = open(p).read(); blk = open(b).read().rstrip("
")
a = s.index('<include name="Furniture_Header_Right">')
g0 = s.index('            <control type="grouplist">', a)
g1 = s.index('
        </control>
    </include>', g0)
open(p, "w").write(s[:g0] + blk + s[g1:])
PY
FUR2="$KODI_ADDONS/skin.arctic.fuse.3/1080i/Includes_Furniture.xml"
[ -f "$FUR2" ] && python3 - "$FUR2" <<'PY'
import sys
p=sys.argv[1]; s=open(p).read()
old='<control type="image"><width>34</width><height>80</height>
                    <aspectratio aligny="center">keep</aspectratio>
                    <texture>special://skin/extras/icons/microchip.png</texture>'
open(p,'w').write(s.replace(old, old.replace('<width>34</width>','<width>46</width>')))
PY
put skin/ytsearch.py "$KODI_ADDONS/skin.arctic.fuse.3"   # YouTube tab click: search prompt
SPOT="$KODI_ADDONS/plugin.audio.spotify/resources/lib"
for f in boxy_snapshot.py plugin_content.py spotty_auth.py main_service.py; do put spotify/$f "$SPOT"; done
put tmdbhelper/cronjob.py "$KODI_ADDONS/plugin.video.themoviedb.helper/resources/tmdbhelper/lib/monitor"
# English subtitles when the audio is not Italian (Kodi service add-on; enabled after the next Kodi start)
rm -rf "$KODI_ADDONS/service.boxy.autosubs"; cp -r "$PATCHES/autosubs/service.boxy.autosubs" "$KODI_ADDONS/" && echo "  installed service.boxy.autosubs"
YT="$KODI_ADDONS/plugin.video.youtube/resources"
put youtube/next_page_item.py "$YT/lib/youtube_plugin/kodion/items"
put youtube/next_page.png "$YT/media"
put youtube/function_cache.py "$YT/lib/youtube_plugin/kodion/sql_store"
put youtube/provider.py "$YT/lib/youtube_plugin/youtube"   # never erase the login on a failed refresh
put jellyfin/playutils.py "$KODI_ADDONS/plugin.video.jellyfin/jellyfin_kodi/helper"   # external subtitles: .srt not .subrip (Kodi needs a known extension)

# Hub rows: IPTV (slot 1101) and YouTube recommendations only (slot 1102)
NODES="$KODI_USERDATA/addon_data/script.skinvariables/nodes/skin.arctic.fuse.3"
mkdir -p "$NODES"; cp -f "$PATCHES"/skinvariables/*.json "$NODES/"

# Settings files: merge keys in while Kodi is stopped (Kodi rewrites them on exit)
merge_settings(){ # merge_settings <file> <id=type=value>...
  local f="$1"; shift; mkdir -p "$(dirname "$f")"
  python3 - "$f" "$@" <<'PY'
import sys, re, os
f, items = sys.argv[1], sys.argv[2:]
s = open(f, encoding="utf-8").read() if os.path.exists(f) else '<settings version="2">\n</settings>\n'
for it in items:
    k, t, v = it.split("=", 2)
    attr = f' type="{t}"' if t else ""
    new = f'    <setting id="{k}"{attr}>{v}</setting>\n'
    pat = re.compile(r'[ \t]*<setting id="%s"[^>]*?(?:/>|>.*?</setting>)\n?' % re.escape(k), re.S)
    s = pat.sub("", s)
    s = s.replace("</settings>", new + "</settings>")
open(f, "w", encoding="utf-8").write(s)
PY
}
merge_settings "$KODI_USERDATA/addon_data/plugin.video.youtube/settings.xml" \
  "kodion.thumbnail.size==5" "kodion.content.max_per_page==31" \
  "kodion.mpd.stream.features==avc1,vp9,hfr,3d,vr,vorbis,mp4a,ssa,ac-3,ec-3,dts,vtt,filter"   # no prefer_dub: always the original soundtrack
# Up Next: play the next episode when the countdown ends, never ask "Still there?"
merge_settings "$KODI_USERDATA/addon_data/service.upnext/settings.xml" "autoPlayMode==0" "playedInARow==0"
merge_settings "$KODI_USERDATA/addon_data/skin.arctic.fuse.3/settings.xml" \
  "HomeSwitcher.1101.Name=string=IPTV" "HomeSwitcher.1101.Mode=string=Wall" \
  "HomeSwitcher.1101.Shortcut.icon=string=special://skin/extras/icons/livetv.png" \
  "HomeSwitcher.1102.Name=string=YouTube" "HomeSwitcher.1102.Mode=string=Wall" \
  "HomeSwitcher.1102.Shortcut.target=string=" \
  "HomeSwitcher.1102.Shortcut.Path=string=RunScript(special://home/addons/skin.arctic.fuse.3/ytsearch.py)" \
  "HomeSwitcher.1103.Name=string=Spotify" "HomeSwitcher.1103.Mode=string=Wall" \
  "Hub.1107.DisableSearch=bool=true" "Hub.1107.DisableGroups=bool=true" \
  "Hub.1107.DisableRecordings=bool=true" "Startup.DisableWaitForLoad=bool=true"
chown -R "$USER_NAME:$USER_NAME" "$KODI_ADDONS" "$KODI_USERDATA"

# IPTV (e.g. Dispatcharr M3U + EPG) feeds the PVR client: the playlist address is
# IPTV_M3U_URL in .env (see below); set the EPG address in the PVR add-on.

# Keep the patched add-ons from being overwritten: never check for / install add-on updates.
krpc '{"jsonrpc":"2.0","id":1,"method":"Settings.SetSettingValue","params":{"setting":"general.addonupdates","value":2}}' >/dev/null 2>&1 || true
sed -i 's#<setting id="general.addonupdates"[^>]*>[^<]*</setting>#<setting id="general.addonupdates" default="false">2</setting>#' "$GS" 2>/dev/null || true

# Persistent (size-capped) journal so a crash/outage can still be diagnosed after reboot.
mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]
Storage=persistent
SystemMaxUse=50M
' > /etc/systemd/journald.conf.d/boxy.conf

# Weekly backup of logins + settings to the NAS over NFS (192.168.42.61:/mnt/main/backups/boxy,
# exported only to boxy, maproot -> boxy-backup, mode 750; override with BOXY_BACKUP_NAS),
# falling back to /var/backups/boxy. Restore = untar -C / and restart Kodi.
install -m 755 "$PATCHES/backup/boxy-backup.sh" /usr/local/bin/boxy-backup.sh
install -m 644 "$PATCHES/backup/boxy-backup.service" "$PATCHES/backup/boxy-backup.timer" /etc/systemd/system/
systemctl daemon-reload; systemctl enable boxy-backup.timer

# Wi-Fi watchdog: NetworkManager can leave Wi-Fi "failed" for days after a router re-key.
# Reconnects after 3 min, restarts NetworkManager after 6, reboots after ~12 (max once / 6 h).
install -m 755 "$PATCHES/network/boxy-netwatch.sh" /usr/local/bin/boxy-netwatch.sh
install -m 644 "$PATCHES/network/boxy-netwatch.service" "$PATCHES/network/boxy-netwatch.timer" /etc/systemd/system/
systemctl daemon-reload; systemctl enable boxy-netwatch.timer
# IPv6 off: YouTube streams stall every ~20 s over IPv6, play fine over IPv4
install -m 644 "$PATCHES/network/99-boxy-noipv6.conf" /etc/sysctl.d/99-boxy-noipv6.conf
sysctl --system >/dev/null

# IPTV playlist for Kodi = Dispatcharr's, with per-channel direct-source overrides
# (/etc/boxy/iptv-overrides.conf; La7 breaks in Dispatcharr's remux at ad breaks).
# Rebuilt at boot + hourly into pvr.iptvsimple/boxy.m3u, which iptvsimple reads as a local file.
install -m 755 "$PATCHES/iptv/boxy-iptv-m3u.py" /usr/local/bin/boxy-iptv-m3u.py
[ -f /etc/boxy/iptv-overrides.conf ] || install -D -m 644 "$PATCHES/iptv/iptv-overrides.conf" /etc/boxy/iptv-overrides.conf
if [ -n "${IPTV_M3U_URL:-}" ]; then
  install -d /etc/boxy; printf 'IPTV_M3U_URL=%s
' "$IPTV_M3U_URL" > /etc/boxy/iptv.conf
elif [ ! -f /etc/boxy/iptv.conf ]; then
  echo "  IPTV: set IPTV_M3U_URL in .env (or /etc/boxy/iptv.conf) to build the playlist"
fi
install -m 644 "$PATCHES/iptv/boxy-iptv-m3u.service" "$PATCHES/iptv/boxy-iptv-m3u.timer" /etc/systemd/system/
systemctl daemon-reload; systemctl enable boxy-iptv-m3u.timer
python3 /usr/local/bin/boxy-iptv-m3u.py || true
IPS="$KODI_USERDATA/addon_data/pvr.iptvsimple/instance-settings-1.xml"
[ -f "$IPS" ] && python3 - "$IPS" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r'<setting id="m3uPathType"[^>]*>[^<]*</setting>', '<setting id="m3uPathType">0</setting>', s)
s = re.sub(r'<setting id="m3uPath"[^>]*(/>|>[^<]*</setting>)',
           '<setting id="m3uPath">/home/barbara/.kodi/userdata/addon_data/pvr.iptvsimple/boxy.m3u</setting>', s)
open(p, "w").write(s)
PY

# HDMI forced on with the projector's own EDID (saved from it, includes its audio
# blocks): Kodi keeps drawing while the projector is off (live view on :8090) and boxy's
# HDMI no longer re-initialises on every projector power cycle. Different display:
# save its /sys/class/drm/card1-HDMI-A-1/edid over boxy-projector-edid.bin.
install -D -m 644 "$PATCHES/projector/boxy-projector-edid.bin" /lib/firmware/edid/boxy-projector.bin
if [ -f "$CMDLINE" ]; then
  python3 - "$CMDLINE" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read().strip()
for flag in ("drm.edid_firmware=HDMI-A-1:edid/boxy-projector.bin", "video=HDMI-A-1:1920x1080@60D"):
    if flag.split("=")[0] + "=" not in s:
        s += " " + flag
open(p, "w").write(s + "\n")
PY
fi

# Projector helper (HY300 Pro / Android TV over ADB): when the projector is turned on
# (back on the network and awake - HDMI is forced on, so the link doesn't show it),
# switch it to its HDMI input once. Its CEC ignores "active source". One-time manual
# step: enable Developer options -> USB/network debugging on the projector, run
# `adb connect <projector-ip>:5555` as barbara and accept "Always allow" on the
# projector. Set the IP with BOXY_PROJECTOR if it differs.
apt-get -y install adb
install -m 755 "$PATCHES/projector/boxy-projector.py" /usr/local/bin/boxy-projector.py
install -m 644 "$PATCHES/projector/boxy-projector.service" /etc/systemd/system/
systemctl daemon-reload; systemctl enable boxy-projector.service

# Projector launcher wallpapers: images in a read-only NFS folder on the NAS are synced to
# the projector's /sdcard/Pictures/boxy-wallpapers over ADB (daily + on every projector
# power-on). Set WALLPAPER_NAS in /etc/boxy/wallpapers.conf (see wallpapers.conf.example), then
# once, in Projectivy: Settings -> Background -> user folder -> Pick folder -> that folder.
install -m 755 "$PATCHES/wallpapers/boxy-wallpapers.sh" /usr/local/bin/boxy-wallpapers.sh
install -d /usr/local/share/boxy/wallpapers
install -m 644 "$(dirname "$PATCHES")/../assets/wallpapers/"*.jpg /usr/local/share/boxy/wallpapers/ 2>/dev/null || true   # default launcher wallpaper
install -m 644 "$PATCHES/wallpapers/boxy-wallpapers.service" "$PATCHES/wallpapers/boxy-wallpapers.timer" /etc/systemd/system/
[ -f /etc/boxy/wallpapers.conf ] || install -D -m 644 "$PATCHES/wallpapers/wallpapers.conf.example" /etc/boxy/wallpapers.conf.example
systemctl daemon-reload; systemctl enable boxy-wallpapers.timer

# "Request on Jellyseerr": TMDb Helper player for movies not in the library (Home row
# "Movies of the month" = TMDb trending, 50 items). Also: TMDb Helper must match the Kodi
# library (use_kodi_local_db=1) and load 3 pages per TMDb list (pagemulti_tmdb=3).
install -D -m 644 "$PATCHES/seerr/boxy-seerr-request.py" /usr/local/share/boxy/boxy-seerr-request.py
[ -f /etc/boxy/jellyseerr.conf ] || install -D -m 640 -o root -g "$USER_NAME" "$PATCHES/seerr/jellyseerr.conf.example" /etc/boxy/jellyseerr.conf
install -D -m 644 -o "$USER_NAME" -g "$USER_NAME" "$PATCHES/seerr/jellyseerr.json"   "$KODI_USERDATA/addon_data/plugin.video.themoviedb.helper/players/jellyseerr.json"
merge_settings "$KODI_USERDATA/addon_data/plugin.video.themoviedb.helper/settings.xml"   "use_kodi_local_db==1" "pagemulti_tmdb==3" \
  "bundled_players==false" "default_player_movies==jellyseerr.json play_movie"
chown -R "$USER_NAME:$USER_NAME" "$KODI_USERDATA/addon_data/plugin.video.themoviedb.helper"
# then put the Jellyseerr API key into /etc/boxy/jellyseerr.conf (Settings -> General -> API Key)

# "boxy screen": Kodi's real screen live in the browser + remote buttons (http://boxy:8090, kodi/kodi)
install -m 755 "$PATCHES/screen/boxy-screen.py" /usr/local/bin/boxy-screen.py
install -m 644 "$PATCHES/screen/boxy-screen.service" /etc/systemd/system/
systemctl daemon-reload; systemctl enable boxy-screen.service
# One Kodi web login for everything (web UI, :8090 page, Siri bridge): /etc/boxy/kodi-web.conf.
# Change it later with:  sudo boxy-set-kodi-login
install -m 755 "$PATCHES/screen/boxy-set-kodi-login" /usr/local/sbin/boxy-set-kodi-login
[ -f /etc/boxy/kodi-web.conf ] || { install -d /etc/boxy; printf 'KODI_WEB_USER=%s
KODI_WEB_PASS=%s
' "$WEB_USER" "$WEB_PASS" > /etc/boxy/kodi-web.conf; }
chown root:"$USER_NAME" /etc/boxy/kodi-web.conf; chmod 640 /etc/boxy/kodi-web.conf
install -d /etc/systemd/system/kodi-siri-bridge.service.d
printf '[Service]
EnvironmentFile=/etc/boxy/kodi-web.conf
' > /etc/systemd/system/kodi-siri-bridge.service.d/kodi-login.conf
systemctl daemon-reload

# Boot splash: paint the boxy image on the framebuffer before systemd starts
# anything, hide the text console (no kernel log, no cursor).
if [ -f "$PATCHES/../../assets/boxy-loading-splash.jpg" ]; then
  # loading animation: still (Kodi's own splash + fallback) and the looping video the boot splash plays
  install -D -m 644 "$PATCHES/../../assets/boxy-loading-splash.jpg" /usr/local/share/boxy/splash.jpg
  install -m 644 "$PATCHES/../../assets/boxy-loading-splash.jpg" /usr/share/kodi/media/splash.jpg
  install -m 644 "$PATCHES/../../assets/boxy-loading-boot.mp4" /usr/local/share/boxy/loading.mp4
  install -m 755 "$PATCHES/boot/boxy-progress.py" /usr/local/bin/boxy-progress.py   # real loading progress for the bar
  install -m 644 "$PATCHES/boot/boxy-progress.service" /etc/systemd/system/boxy-progress.service
  install -m 755 "$PATCHES/boot/boxy-splash.sh" /usr/local/bin/boxy-splash.sh
  install -m 644 "$PATCHES/boot/boxy-splash.service" /etc/systemd/system/boxy-splash.service
  systemctl daemon-reload; systemctl enable boxy-progress.service boxy-splash.service
  grep -q 'systemd.show_status' "$CMDLINE" 2>/dev/null || sed -i '1 s/$/ systemd.show_status=false/' "$CMDLINE"
elif [ -f "$PATCHES/../../assets/boxy-splash.jpg" ]; then
  install -D -m 644 "$PATCHES/../../assets/boxy-splash.jpg" /usr/local/share/boxy/splash.jpg
  install -m 755 "$PATCHES/boot/boxy-splash.sh" /usr/local/bin/boxy-splash.sh
  install -m 644 "$PATCHES/boot/boxy-splash.service" /etc/systemd/system/boxy-splash.service
  systemctl daemon-reload; systemctl enable boxy-splash.service
  grep -q 'systemd.show_status' "$CMDLINE" 2>/dev/null || sed -i '1 s/$/ systemd.show_status=false/' "$CMDLINE"
fi

systemctl start kodi.service

cat <<DONE

=============================================================================
 BASE SETUP COMPLETE.  Reboot, then finish these interactive steps:

 Control the box now via TV remote (HDMI-CEC) or the web remote:
     http://<pi-ip>:8080     user: kodi   pass: kodi

 1) JELLYFIN:  open the Jellyfin add-on -> log in to your server
    ($JELLYFIN_URL , or direct $JELLYFIN_DIRECT to
    bypass the reverse proxy) -> "Add libraries" -> pick Movies/TV.
    (The internal name must resolve — see NETWORK note.)
    Then in the add-on's settings.xml (addon_data/plugin.video.jellyfin/):
      - syncDuringPlay=false   <-- IMPORTANT: library sync during playback
                                    crashes video; keep it off.
      - maxBitrate=17 (20 Mbit/s) over Wi-Fi: ~38 Mbit/s Blu-ray remuxes
        buffer otherwise; bigger files get transcoded by the server. On a
        wired box leave it unlimited (23) to direct-play everything.
 2) YOUTUBE:   open the YouTube add-on -> sign in at google.com/device.
 3) SIRI REMOTE: pair it, then put its MAC in .env (REMOTE_MAC), re-run
    this script (or edit the service's Environment=REMOTE_MAC), and restart:
        cd ~/a2854-siri-remote-linux
        python3 a2854_pair.py --pair --seconds 100 --min-rssi -55
        # hold Back + Volume-Up on the remote, on top of the BT adapter
        sudo systemctl restart kodi-siri-bridge.service

 NETWORK: keep the DNS the router hands out (DHCP); it has to resolve
   $JELLYFIN_URL. Don't pin a resolver on the box: after a LAN renumber the
   dead address adds 5 s to every lookup and Jellyfin playback fails. Check:
          curl -so /dev/null -w '%{time_namelookup}\n' $JELLYFIN_URL

 PI 5 vs PI 3: on the Pi 5 the onboard WiFi/BT work, so you do NOT need the
   USB dongles, the 'dtoverlay=disable-bt' line, the bt-fix service, or the
   zram / low-RAM tweaks that the Pi 3 needed.
=============================================================================
DONE
