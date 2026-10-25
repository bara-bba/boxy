#!/usr/bin/env python3
"""boxy projector helper (HY300 Pro, Android TV 11, reached over ADB/Wi-Fi).

When the projector is turned on (boxy's HDMI link comes back up), switch it once to
its HDMI input (boxy) if it isn't already showing HDMI. CEC "active source" is ignored by this projector, so this uses ADB to
start its HDMI viewer app. Runs as barbara (her ADB key is the one the projector trusts).
"""
import os, subprocess, time

PROJ = os.environ.get("BOXY_PROJECTOR", "192.168.42.103:5555")
HDMI_STATUS = "/sys/class/drm/card1-HDMI-A-1/status"
HDMI_APP = "com.softwinner.awlivetv/.MainActivity"
PROJECTIVY_TV = "com.spocky.projengmenu/.ui.guidedActions.activities.input.InternalTvActivity"


def log(msg):
    print(msg, flush=True)


def adb(*args, timeout=10):
    try:
        return subprocess.run(["adb", "-s", PROJ, *args], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None


def connected():
    out = subprocess.run(["adb", "devices"], capture_output=True, text=True).stdout
    if f"{PROJ}\tdevice" in out:
        return True
    subprocess.run(["adb", "connect", PROJ], capture_output=True, text=True, timeout=10)
    out = subprocess.run(["adb", "devices"], capture_output=True, text=True).stdout
    return f"{PROJ}\tdevice" in out


def awake():
    r = adb("shell", "dumpsys", "power", timeout=6)
    if r is None or r.returncode != 0:
        # after the projector sleeps, adb keeps a dead TCP session that still lists as
        # "device" but never answers - drop it so the next poll reconnects
        subprocess.run(["adb", "disconnect", PROJ], capture_output=True, text=True, timeout=10)
        return False
    return "mWakefulness=Awake" in r.stdout


def foreground():
    r = adb("shell", "dumpsys", "activity", "activities")
    if not r:
        return ""
    for line in r.stdout.splitlines():
        if "mResumedActivity" in line:
            return line
    return ""


def hdmi_connected():
    try:
        return open(HDMI_STATUS).read().strip() == "connected"
    except OSError:
        return False


def switch_to_hdmi():
    """Called once per projector power-on. Retries for ~60 s while the projector boots."""
    deadline = time.time() + 60
    while time.time() < deadline:
        if hdmi_connected() and connected() and awake():
            fg = foreground()
            if "awlivetv" in fg:
                log("projector already on HDMI")
                return
            if fg:
                adb("shell", "am", "start", "-n", HDMI_APP)
                time.sleep(3)
                if "awlivetv" in foreground():
                    log("projector switched to HDMI (boxy)")
                    return
        time.sleep(3)
    log("could not switch projector to HDMI within 60 s")


def main():
    # The projector drops the HDMI link when it sleeps and restores it when it wakes,
    # so a disconnected -> connected edge on boxy's HDMI port = "projector turned on".
    log(f"watching projector {PROJ} (wake = HDMI link coming back)")
    prev = hdmi_connected()
    while True:
        now = hdmi_connected()
        if now and not prev:
            log("projector turned on (HDMI link up)")
            switch_to_hdmi()
        elif now and connected():
            # Projectivy's HDMI tiles open its own TV player, which can't show this
            # projector's HDMI input - hand over to the vendor HDMI viewer instead.
            if PROJECTIVY_TV in foreground():
                adb("shell", "am", "start", "-n", HDMI_APP)
                log("Projectivy HDMI tile -> opened the projector's HDMI viewer")
                time.sleep(4)          # let the viewer come up before polling again
        prev = now
        time.sleep(2)


if __name__ == "__main__":
    main()
