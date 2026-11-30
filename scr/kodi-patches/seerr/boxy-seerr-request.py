"""Request a movie on Jellyseerr from Kodi (run via RunScript by the TMDb Helper player
"Request on Jellyseerr").  argv: movie <tmdb_id> [title]

Config: /etc/boxy/jellyseerr.conf  (root:barbara, 640)
    URL=http://192.168.42.68:5055
    API_KEY=<Jellyseerr Settings -> General -> API Key>
"""
import json
import sys
import urllib.error
import urllib.request

import xbmc
import xbmcgui

CONF = "/etc/boxy/jellyseerr.conf"
ICON = "special://home/addons/plugin.video.themoviedb.helper/icon.png"


def toast(msg, ms=5000):
    xbmcgui.Dialog().notification("Jellyseerr", msg, ICON, ms)


def conf():
    c = {}
    try:
        for line in open(CONF, encoding="utf-8"):
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.split("=", 1)
                c[k.strip()] = v.strip()
    except OSError:
        pass
    return c


def call(c, method, path, body=None):
    req = urllib.request.Request(
        c["URL"].rstrip("/") + "/api/v1" + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"X-Api-Key": c["API_KEY"], "Content-Type": "application/json", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.loads(r.read() or b"{}")


def main():
    media_type = sys.argv[1] if len(sys.argv) > 1 else "movie"
    tmdb = sys.argv[2] if len(sys.argv) > 2 else ""
    title = sys.argv[3] if len(sys.argv) > 3 else "this movie"
    c = conf()
    if not c.get("URL") or not c.get("API_KEY"):
        toast("Not configured: add URL and API_KEY to " + CONF)
        return
    if not tmdb.isdigit():
        toast("No TMDb id for " + title)
        return
    try:
        info = call(c, "GET", f"/{media_type}/{tmdb}")
        status = (info.get("mediaInfo") or {}).get("status")       # 2 pending, 3 processing, 4 partial, 5 available
        name = info.get("title") or info.get("name") or title
        if status == 5:
            toast(f"{name} is already available - it will appear after the next library sync")
            return
        if status in (2, 3, 4):
            toast(f"{name} is already requested")
            return
        # no confirmation dialog: TMDb Helper closes dialogs right after launching a "player",
        # and choosing "Request on Jellyseerr" already is the confirmation
        call(c, "POST", "/request", {"mediaType": media_type, "mediaId": int(tmdb)})
        toast(f"Requested: {name}")
    except urllib.error.HTTPError as e:
        toast(f"Request failed (HTTP {e.code})")
    except Exception as e:  # network down etc.
        xbmc.log(f"boxy-seerr: {e}", xbmc.LOGWARNING)
        toast("Jellyseerr not reachable")


main()
