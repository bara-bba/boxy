"""Boxy: if the audio is not Italian, turn on English subtitles.

Runs inside Kodi (no web login needed). Acts once per playback start, so
anything you pick by hand afterwards stays as you set it.
"""
import json
import os
import subprocess
import time

import xbmc
import xbmcgui

HOME = {"ita", "it", "italian", "italiano"}      # audio languages that need no subtitles
WANT = {"eng", "en", "english"}                  # subtitle language to switch on
TRIES, WAIT = 8, 1.0                             # external subtitles can show up a moment late


def rpc(method, **params):
    q = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
    return json.loads(xbmc.executeJSONRPC(json.dumps(q))).get("result")


def active_video_player():
    for p in rpc("Player.GetActivePlayers") or []:
        if p.get("type") == "video":
            return p["playerid"]
    return None


def lang(s):
    return (s.get("language") or "").strip().lower()


def rank(s):
    """Lower is better: full subtitles, then not SDH/CC, then not forced."""
    name = (s.get("name") or "").lower()
    forced = "forced" in name
    sdh = any(w in name for w in ("sdh", "hearing", "caption", " cc"))
    return (forced, sdh)


def run(player_id):
    props = rpc("Player.GetProperties", playerid=player_id,
                properties=["currentaudiostream", "audiostreams", "subtitles", "currentsubtitle", "subtitleenabled"])
    if not props:
        return False
    audio = lang(props.get("currentaudiostream") or {})
    if not audio or audio == "und" or audio in HOME:
        return True                                  # Italian or unknown: leave Kodi's own choice
    cur = props.get("currentsubtitle") or {}
    if props.get("subtitleenabled") and lang(cur) in WANT:
        return True                                  # already English
    english = sorted((s for s in props.get("subtitles") or [] if lang(s) in WANT), key=rank)
    if not english:
        return False                                 # not there yet: caller retries
    pick = english[0]
    rpc("Player.SetSubtitle", playerid=player_id, subtitle=pick["index"], enable=True)
    xbmc.log("boxy.autosubs: audio '%s' -> English subtitle #%s (%s)" % (audio, pick["index"], pick.get("name")),
             xbmc.LOGINFO)
    return True


class Watcher(xbmc.Player):
    def onAVStarted(self):
        mon = xbmc.Monitor()
        for _ in range(TRIES):
            pid = active_video_player()
            if pid is not None:
                try:
                    if run(pid):
                        return
                except Exception as exc:             # never break playback
                    xbmc.log("boxy.autosubs: %s" % exc, xbmc.LOGWARNING)
                    return
            if mon.waitForAbort(WAIT):
                return
        xbmc.log("boxy.autosubs: no English subtitle found", xbmc.LOGINFO)


LOG_LINES, LOG_WIDTH = 72, 300
PROGRESS_FILE = "/run/boxy-progress"


def log_tail():
    """The newest system log lines in dmesg style, so the loading screen carries on from the boot console."""
    try:
        out = subprocess.run(["journalctl", "-b", "-n", str(LOG_LINES), "-o", "short-monotonic", "--no-hostname",
                              "--no-pager"], capture_output=True, text=True, timeout=4).stdout
    except Exception:
        return ""
    return chr(10).join(l[:LOG_WIDTH].replace("[", "(").replace("]", ")") for l in out.splitlines()[-LOG_LINES:])


def progress():
    try:
        with open(PROGRESS_FILE) as f:
            return str(int(float(f.read().strip() or 0)))
    except (OSError, ValueError):
        return "0"


CYCLE, HOLD_SETTLED, CLOSE_TIME, HOLD_STILL = 3.2, 0.5, 0.5, 2.0   # as in assets/boxy-loading.html


def finish(monitor, home, started):
    """Loading is done (the HTML design's complete()): the bar is full and the log fades; the echoes finish their
    current breathing cycle and settle; 0.5 s hold; the bar converges to the centre; 2 s with only the word; then home."""
    home.setProperty("BoxyProgress", "100")
    home.setProperty("BoxyDone", "1")
    to_cycle_end = CYCLE - ((time.monotonic() - started) % CYCLE)
    if to_cycle_end > 0.05 and monitor.waitForAbort(to_cycle_end):
        return
    home.clearProperty("BoxyBreathe")
    if monitor.waitForAbort(HOLD_SETTLED):
        return
    home.setProperty("BoxyClosing", "1")
    if monitor.waitForAbort(CLOSE_TIME + HOLD_STILL):
        return
    home.clearProperty("BoxyShow")


DEMO_TRIGGER = "/tmp/boxy-demo"


def demo(monitor, home):
    """Preview of the whole loading screen without rebooting: `touch /tmp/boxy-demo` on the box."""
    home.clearProperty("BoxyDone")
    home.clearProperty("BoxyClosing")
    home.setProperty("BoxyShow", "1")
    home.setProperty("BoxyBreathe", "1")
    started = time.monotonic()
    for step in range(0, 101, 2):                                        # a fake 10 s load
        home.setProperty("BoxyLog", log_tail())
        home.setProperty("BoxyProgress", str(step))
        if monitor.waitForAbort(0.2):
            return
    finish(monitor, home, started)
    home.clearProperty("BoxyLog")
    home.clearProperty("BoxyProgress")


MIN_SHOW, MAX_SHOW, READY = 6.4, 90.0, 96     # at least two breathing cycles on screen; give up after 90 s; progress meaning "home built"


def begin(home):
    home.clearProperty("BoxyDone")
    home.clearProperty("BoxyClosing")
    home.setProperty("BoxyShow", "1")
    home.setProperty("BoxyBreathe", "1")
    return time.monotonic()


if __name__ == "__main__":
    watcher = Watcher()
    monitor = xbmc.Monitor()
    home = xbmcgui.Window(10000)
    # The loading screen belongs to this add-on, not to the skin's splash timer: that timer can be over in a
    # second on a quick start, which left only Kodi's still splash. So it starts as soon as the service does.
    started, loading, was_alarm = begin(home), True, False
    while not monitor.abortRequested():
        if os.path.exists(DEMO_TRIGGER):
            try:
                os.remove(DEMO_TRIGGER)
            except OSError:
                pass
            demo(monitor, home)
            started, loading = 0.0, False
            continue
        alarm = bool(xbmc.getCondVisibility("System.HasAlarm(SplashTimeOut)"))      # the skin's own loading phase
        if alarm and not was_alarm and not loading:
            started, loading = begin(home), True
        was_alarm = alarm
        if loading:
            home.setProperty("BoxyLog", log_tail())
            prog = progress()
            home.setProperty("BoxyProgress", prog)
            elapsed = time.monotonic() - started
            if (elapsed >= MIN_SHOW and not alarm and int(prog) >= READY) or elapsed >= MAX_SHOW:
                loading = False
                finish(monitor, home, started)
                home.clearProperty("BoxyLog")
                home.clearProperty("BoxyProgress")
            wait = 0.5
        else:
            wait = 1.0
        monitor.waitForAbort(wait)
