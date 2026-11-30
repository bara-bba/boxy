#!/usr/bin/env python3
"""Loading progress for the boxy loading screen (boot splash bar and Kodi's startup bar).

Writes /run/boxy-progress (0-99) and /run/boxy-bar.txt (that many bar glyphs, read by ffmpeg's drawtext).
Progress follows what the box is really doing: systemd targets reached, Kodi's process up, skin loaded,
home screen built. Between two milestones it creeps toward the next one so the bar never looks stuck, but it
never reaches a milestone before the box does, and it only goes forward (until Kodi restarts).
"""
import math
import os
import subprocess
import time

OUT, BAR = "/run/boxy-progress", "/run/boxy-bar.txt"
KODI_LOG = "/home/barbara/.kodi/temp/kodi.log"
GLYPHS, GLYPH = 53, "▁"                    # bar length in glyphs (383 px at 12 px type)
# stage floors / next milestone / time constant in seconds, from measured boots of the Pi 5
STAGES = [(0, 25, 6.0),      # 0 booting
          (25, 45, 5.0),     # 1 sysinit.target reached
          (45, 62, 12.0),    # 2 network online, kodi.service started
          (62, 78, 4.0),     # 3 kodi process running
          (78, 88, 1.5),     # 4 skin loaded
          (88, 96, 2.0),     # 5 application running
          (96, 99, 6.0)]     # 6 home screen built


def run(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=5).stdout
    except Exception:
        return ""


def kodi_pid():
    out = run("pgrep", "-x", "kodi.bin").split()
    return out[0] if out else None


def log_text():
    try:
        with open(KODI_LOG, "rb") as f:
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


def detect(pid):
    states = run("systemctl", "is-active", "sysinit.target", "network-online.target").split()
    stage = 0
    if states[:1] == ["active"]:
        stage = 1
    if states[1:2] == ["active"]:
        stage = 2
    if pid:
        stage = 3
        text = log_text()
        for needle, st in (("load skin from", 4), ("Running the application", 5), ("Loading skin file: Home.xml", 6)):
            if needle in text:
                stage = st
    return stage


def write(p):
    p = int(max(0, min(99, p)))
    for path, text in ((OUT, str(p)), (BAR, GLYPH * round(GLYPHS * p / 100))):
        with open(path + ".tmp", "w") as f:
            f.write(text)
        os.replace(path + ".tmp", path)


def main():
    stage, entered, shown, last_pid, tick = 0, time.time(), 0.0, None, 0
    write(0)
    while True:
        pid = kodi_pid()
        if last_pid and pid != last_pid:         # Kodi restarted or went away: show the Kodi part again
            stage, entered, shown = 2, time.time(), 45.0
        last_pid = pid or last_pid if pid else None
        if tick % 2 == 0 or pid is None:
            new = detect(pid)
            if new > stage:
                stage, entered = new, time.time()
        floor, nxt, tau = STAGES[stage]
        creep = floor + (nxt - floor - 1) * (1 - math.exp(-(time.time() - entered) / tau))
        shown = max(shown, floor, creep)
        write(shown)
        tick += 1
        time.sleep(0.5)


if __name__ == "__main__":
    main()
