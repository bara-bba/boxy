#!/bin/sh
# Boot screen on the framebuffer, as early as possible: boxy's loading animation (outlined BOXY with
# breathing echoes) on black, a console-style boot log filling the screen from the top-left corner like the
# default Linux console, and a hairline bar showing the REAL loading progress (boxy-progress.py).
# Kodi's loading screen continues the same look until the home screen is ready. Text sits behind the word.
IMG=/usr/local/share/boxy/splash.jpg
VID=/usr/local/share/boxy/loading.mp4
FONT=/home/barbara/.kodi/addons/skin.arctic.fuse.3/fonts/CommitMono-400-Regular.ttf
[ -r "$FONT" ] || FONT=/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf
LOG=/run/boxy-bootlog.txt
BAR=/run/boxy-bar.txt
LINES=72
for i in $(seq 1 100); do [ -e /dev/fb0 ] && break; sleep 0.1; done
for v in /sys/class/vtconsole/vtcon*; do
  grep -q "frame buffer" "$v/name" 2>/dev/null && echo 0 > "$v/bind" 2>/dev/null
done

plain() { exec ffmpeg -nostdin -loglevel error -i "$IMG" -vf scale=1920:1080 -pix_fmt rgb565le -f fbdev /dev/fb0; }
[ -r "$FONT" ] || plain

: > "$LOG"; [ -e "$BAR" ] || : > "$BAR"
# log feeder: the newest journal lines in dmesg style ("[   12.345678] ..."), twice a second
( while :; do
    journalctl -b -n $LINES -o short-monotonic --no-hostname --no-pager 2>/dev/null | cut -c1-300 > "$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"
    sleep 0.5
  done ) &
FEED=$!

if [ -r "$VID" ]; then ANIM="-re -stream_loop -1 -i $VID"; else ANIM="-loop 1 -framerate 25 -i $IMG"; fi
# text first (dim grey, with a clear black window behind the word and bar), then the animation blended on top with "lighten", then the progress bar glyphs
# shellcheck disable=SC2086
ffmpeg -nostdin -loglevel error -f lavfi -i "color=c=black:s=1920x1080:r=25" $ANIM \
  -filter_complex "[0:v]drawtext=fontfile=$FONT:textfile=$LOG:reload=1:expansion=none:x=16:y=12:fontsize=10:fontcolor=white@0.62,drawbox=x=724:y=460:w=472:h=221:color=black:t=fill[t];[1:v]scale=1920:1080[a];[t][a]blend=all_mode=lighten:shortest=1,drawtext=fontfile=/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf:textfile=$BAR:reload=1:expansion=none:fontsize=12:x=767:y=651:fontcolor=white,format=rgb565le" \
  -f fbdev /dev/fb0 &
FF=$!
trap 'kill $FEED $FF 2>/dev/null; exit 0' TERM INT

# hand over: once Kodi's process has been up a few seconds (its own screen is showing), stop painting
n=0
while kill -0 $FF 2>/dev/null; do
  if pgrep -x kodi.bin >/dev/null 2>&1; then n=$((n+1)); else n=0; fi
  [ $n -ge 8 ] && break
  sleep 0.5
done
kill $FEED $FF 2>/dev/null
exit 0
