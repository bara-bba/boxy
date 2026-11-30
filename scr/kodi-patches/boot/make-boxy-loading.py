#!/usr/bin/env python3
"""Render boxy's loading animation (assets/boxy-loading.html, scaled for a 1080p screen).

Outputs
  skin/boxy_word.png          outlined BOXY word on transparency (Kodi loading screen)
  assets/boxy-loading-splash.jpg  first frame as a still (Kodi's own splash and the boot fallback)
  assets/boxy-loading-boot.mp4  3.2 s seamless loop of the whole animation on black (boot splash, played by ffmpeg)

Same motion as the HTML: the word stays put, two echoes breathe 8 px up / down (0 -> 35 % opacity, 0.96 -> 1 scale),
and the hairline bar's track sits below (its fill is the live loading progress, not part of the loop).
usage: make-boxy-loading.py [ffmpeg]

The font (Guisol Bold, by Holis Majid) is not part of this repo: get your own copy and put it in
assets/fonts/Guisol-Bold.ttf (gitignored), or point BOXY_FONT at it. Only needed to re-render;
the rendered images and video are already in the repo.
"""
import os
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
FONT = os.environ.get("BOXY_FONT") or os.path.join(ROOT, "assets", "fonts", "Guisol-Bold.ttf")
W, H, FPS, LOOP = 1920, 1080, 25, 3.2
ECHO_ALPHA = 0.35                         # as in assets/boxy-loading.html
K = 1.75                                  # the HTML is tuned for ~88 px type; bigger reads better from a projector
FONT_PX, STROKE = round(88 * K), 1.5 * K
RISE, BAR_W, BAR_H, GAP, STACK = round(8 * K), 383, 2, round(8 * K), round(120 * K)   # 383 = 53 bar glyphs at 12 px
SS = 4                                    # supersample for smooth outlines


def word_image():
    font = ImageFont.truetype(FONT, FONT_PX * SS)
    box = font.getbbox("BOXY")
    pad = int(STROKE * SS) + 8 * SS
    w, h = box[2] - box[0] + 2 * pad, box[3] - box[1] + 2 * pad
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).text((pad - box[0], pad - box[1]), "BOXY", font=font, fill=255)
    r = max(1, round(STROKE * SS / 2))
    k = 2 * r + 1
    outline = np.clip(np.asarray(mask.filter(ImageFilter.MaxFilter(k)), np.int16)
                      - np.asarray(mask.filter(ImageFilter.MinFilter(k)), np.int16), 0, 255).astype(np.uint8)
    img = Image.new("RGBA", (w, h), (255, 255, 255, 0))
    img.putalpha(Image.fromarray(outline))
    return img.resize((w // SS, h // SS), Image.LANCZOS)


def ease(t):                              # CSS ease-in-out: cubic-bezier(.42, 0, .58, 1)
    lo, hi = 0.0, 1.0
    for _ in range(40):
        m = (lo + hi) / 2
        x = 3 * (1 - m) ** 2 * m * 0.42 + 3 * (1 - m) * m ** 2 * 0.58 + m ** 3
        lo, hi = (m, hi) if x < t else (lo, m)
    m = (lo + hi) / 2
    return 3 * (1 - m) ** 2 * m * 0 + 3 * (1 - m) * m ** 2 * 1 + m ** 3


def breathe(p):                           # 0 -> 1 -> 0 over the loop, eased each half
    return ease(p * 2) if p < 0.5 else ease((1 - p) * 2)


def frame(word, p):
    canvas = Image.new("RGB", (W, H), (0, 0, 0))
    total = STACK + GAP + BAR_H
    top = (H - total) / 2
    cy, bar_y = top + STACK / 2, round(top + STACK + GAP)
    b = breathe(p)

    def put(img, dy, scale, alpha):
        if alpha <= 0:
            return
        im = img.resize((max(1, round(img.width * scale)), max(1, round(img.height * scale))), Image.LANCZOS)
        a = im.getchannel("A").point(lambda v: int(v * alpha))
        canvas.paste((255, 255, 255), (round(W / 2 - im.width / 2), round(cy + dy - im.height / 2)), a)

    put(word, -RISE * b, 0.96 + 0.04 * b, ECHO_ALPHA * b)     # echo above
    put(word, +RISE * b, 0.96 + 0.04 * b, ECHO_ALPHA * b)     # echo below
    put(word, 0, 1, 1)                                  # the word itself
    # only the faint track: the fill is the real loading progress, drawn live by the boot script / Kodi skin
    x0 = round(W / 2 - BAR_W / 2)
    ImageDraw.Draw(canvas).rectangle([x0, bar_y, x0 + BAR_W - 1, bar_y + BAR_H - 1], fill=(64, 64, 64))
    return canvas


def main():
    ffmpeg = sys.argv[1] if len(sys.argv) > 1 else "ffmpeg"
    if not os.path.isfile(FONT):
        sys.exit(f"font not found: {FONT} (see the note at the top of this script)")
    word = word_image()
    word.save(os.path.join(HERE, "..", "skin", "boxy_word.png"))
    out = os.path.join(ROOT, "assets", "boxy-loading-boot.mp4")
    n = round(LOOP * FPS)
    p = subprocess.Popen([ffmpeg, "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}",
                          "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-preset", "slow", "-crf", "14",
                          "-pix_fmt", "yuv420p", "-movflags", "+faststart", out], stdin=subprocess.PIPE)
    for i in range(n):
        p.stdin.write(frame(word, i / n).tobytes())
    p.stdin.close()
    p.wait()
    print("word", word.size, "->", out, os.path.getsize(out), "bytes,", n, "frames")
    frame(word, 0).save(os.path.join(ROOT, "assets", "boxy-loading-splash.jpg"), quality=95)   # still: first frame of the loop


if __name__ == "__main__":
    main()
