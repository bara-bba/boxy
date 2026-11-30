#!/usr/bin/env python3
"""boxy projector helper (HY300 Pro, Android TV 11, reached over ADB/Wi-Fi).

When the projector is turned on (it comes back on the network, awake), switch it once to
its HDMI input (boxy) if it isn't already showing HDMI. CEC "active source" is ignored by this projector, so this uses ADB to
start its HDMI viewer app. Runs as barbara (her ADB key is the one the projector trusts).
"""
import os, socket, subprocess, time

PROJ = os.environ.get("BOXY_PROJECTOR", "192.168.42.103:5555")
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


def switch_to_hdmi():
    """Called once per projector power-on. Retries for ~60 s while the projector boots."""
    deadline = time.time() + 60
    while time.time() < deadline:
        if connected() and awake():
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


def reachable():
    # plain TCP probe of the projector's adb port: independent of adb's (possibly stale) session
    host, port = PROJ.rsplit(":", 1)
    try:
        socket.create_connection((host, int(port)), timeout=2).close()
        return True
    except OSError:
        return False


def projector_on():
    return reachable() and connected() and awake()


def main():
    # boxy's HDMI port is forced "connected" (kernel cmdline + the projector's EDID, so Kodi
    # keeps drawing while the projector is off), so the HDMI link no longer shows power-ons.
    # Wake = the projector coming back on the network and reporting Awake (in standby its
    # Wi-Fi goes quiet). Off needs 3 misses in a row, so a dropped probe isn't a power cycle.
    log(f"watching projector {PROJ} (wake = back on the network and awake)")
    on, misses = projector_on(), 0
    while True:
        if projector_on():
            misses = 0
            if not on:
                on = True
                log("projector turned on")
                switch_to_hdmi()
                # refresh the launcher wallpapers from the NAS (no-op unless configured)
                subprocess.run(["sudo", "-n", "systemctl", "start", "--no-block", "boxy-wallpapers.service"],
                               capture_output=True)
                continue
            # Projectivy's HDMI tiles open its own TV player, which can't show this
            # projector's HDMI input - hand over to the vendor HDMI viewer instead.
            if PROJECTIVY_TV in foreground():
                adb("shell", "am", "start", "-n", HDMI_APP)
                log("Projectivy HDMI tile -> opened the projector's HDMI viewer")
                time.sleep(4)          # let the viewer come up before polling again
        else:
            misses += 1
            if on and misses >= 3:
                on = False
                log("projector off")
        time.sleep(3)


if __name__ == "__main__":
    main()
