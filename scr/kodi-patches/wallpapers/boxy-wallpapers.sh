#!/bin/sh
# Keep the projector's Projectivy wallpaper folder in step with a folder on the NAS.
# Source = a read-only NFS export (WALLPAPER_NAS) or, for testing, a local folder
# (WALLPAPER_SRC); with neither set, the wallpapers shipped with boxy
# (/usr/local/share/boxy/wallpapers) are used. Every image is scaled/cropped to 1920x1080 JPEG (cached in
# /var/cache/boxy-wallpapers), then pushed to /sdcard/Pictures/boxy-wallpapers over ADB;
# images removed from the source are removed from the projector too.
# In Projectivy: Settings -> Background -> user folder -> "Pick folder" -> Pictures/boxy-wallpapers.
# Config: /etc/boxy/wallpapers.conf (see wallpapers.conf.example). Runs as root (mount),
# talks to the projector as barbara (her ADB key is the trusted one).
set -eu
CONF=/etc/boxy/wallpapers.conf
[ -f "$CONF" ] && . "$CONF"
NAS="${WALLPAPER_NAS:-}"
SRC="${WALLPAPER_SRC:-}"
PROJ="${BOXY_PROJECTOR:-192.168.42.103:5555}"
REMOTE=/sdcard/Pictures/boxy-wallpapers
CACHE=/var/cache/boxy-wallpapers
MNT=/mnt/boxy-wallpapers
LOG="logger -t boxy-wallpapers"
adb() { runuser -u barbara -- adb -s "$PROJ" "$@"; }

say() { echo "$*"; $LOG "$*"; }
[ -n "$NAS$SRC" ] || SRC=/usr/local/share/boxy/wallpapers   # default: boxy's own

# projector asleep/unreachable: nothing to do now; the next power-on or daily run retries
timeout 10 runuser -u barbara -- adb connect "$PROJ" >/dev/null 2>&1 || true
timeout 15 runuser -u barbara -- adb -s "$PROJ" shell true >/dev/null 2>&1 \
  || { say "projector not reachable, skipping"; exit 0; }

mounted=""
cleanup() { [ -n "$mounted" ] && umount "$MNT" 2>/dev/null || true; }
trap cleanup EXIT
if [ -z "$SRC" ]; then
  mkdir -p "$MNT"
  timeout 30 mount -t nfs -o ro,soft,timeo=100,retrans=2 "$NAS" "$MNT" 2>/dev/null \
    || { say "NAS $NAS not reachable, skipping"; exit 0; }
  mounted=1; SRC="$MNT"
fi

mkdir -p "$CACHE"; chmod 755 "$CACHE"
WANT=$(mktemp); trap 'rm -f "$WANT"; cleanup' EXIT
find "$SRC" -maxdepth 3 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) |
while IFS= read -r f; do
  base=$(basename "$f"); base=${base%.*}
  name="$(printf '%s' "$base" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-60)-$(printf '%s' "$f" | cksum | cut -d' ' -f1).jpg"
  echo "$name" >> "$WANT"
  out="$CACHE/$name"
  if [ ! -f "$out" ] || [ "$f" -nt "$out" ]; then
    ffmpeg -nostdin -loglevel error -y -i "$f" -frames:v 1 \
      -vf "scale=1920:1080:force_original_aspect_ratio=increase,crop=1920:1080" -q:v 3 "$out.tmp.jpg" \
      && mv "$out.tmp.jpg" "$out" && chmod 644 "$out" || { rm -f "$out.tmp.jpg"; sed -i '$d' "$WANT"; $LOG "could not convert $f"; }
  fi
done

# an unmounted/empty source must never wipe the projector
n=$(wc -l < "$WANT")
[ "$n" -gt 0 ] || { say "no images found in the source, leaving the projector as is"; exit 0; }
for f in "$CACHE"/*.jpg; do [ -e "$f" ] || continue; grep -qxF "$(basename "$f")" "$WANT" || rm -f "$f"; done

adb shell "mkdir -p $REMOTE" >/dev/null
adb shell "ls -1 $REMOTE" 2>/dev/null | tr -d '\r' | while IFS= read -r r; do
  [ -n "$r" ] && { grep -qxF "$r" "$WANT" || adb shell "rm -f '$REMOTE/$r'"; }
done
adb push --sync "$CACHE/." "$REMOTE/" >/dev/null
say "wallpapers: $n image(s) in sync with the projector ($REMOTE)"
