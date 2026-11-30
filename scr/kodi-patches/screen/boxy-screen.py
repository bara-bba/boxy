#!/usr/bin/env python3
"""boxy screen: Kodi's real screen in the browser (http://boxy:8090) + remote buttons.

Live view = KMS capture of Kodi's GUI plane (ffmpeg kmsgrab -> MJPEG), only while a
browser is watching. Buttons/keys go to Kodi's JSON-RPC. Fullscreen video is on a
separate hardware plane and is not captured (menus/OSD are). Login = Kodi web login.
"""
import base64
import json
import subprocess
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8090
KODI = "http://localhost:8080/jsonrpc"


def _login():
    # same login as Kodi's web interface: /etc/boxy/kodi-web.conf (set with boxy-set-kodi-login)
    c = {"KODI_WEB_USER": "kodi", "KODI_WEB_PASS": "kodi"}
    try:
        for line in open("/etc/boxy/kodi-web.conf", encoding="utf-8"):
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1)
                c[k.strip()] = v
    except OSError:
        pass
    return base64.b64encode(f"{c['KODI_WEB_USER']}:{c['KODI_WEB_PASS']}".encode()).decode()


AUTH = _login()
LOGOS = {   # ship with the kodi package; also the tab icon
    "/logo.svg": ("/usr/share/icons/hicolor/scalable/apps/kodi.svg", "image/svg+xml"),
    "/logo.png": ("/usr/share/icons/hicolor/256x256/apps/kodi.png", "image/png"),
    "/favicon.ico": ("/usr/share/icons/hicolor/32x32/apps/kodi.png", "image/png"),
}
PLANE = "107"          # Kodi GUI plane on boxy (vc4, card1)
FPS = "4"

ACTIONS = {
    "up": ("Input.Up", {}), "down": ("Input.Down", {}), "left": ("Input.Left", {}),
    "right": ("Input.Right", {}), "ok": ("Input.Select", {}), "back": ("Input.Back", {}),
    "home": ("Input.Home", {}), "menu": ("Input.ContextMenu", {}), "info": ("Input.Info", {}),
    "playpause": ("Input.ExecuteAction", {"action": "playpause"}),
    "stop": ("Input.ExecuteAction", {"action": "stop"}),
    "volup": ("Input.ExecuteAction", {"action": "volumeup"}),
    "voldown": ("Input.ExecuteAction", {"action": "volumedown"}),
    "mute": ("Input.ExecuteAction", {"action": "mute"}),
}

PAGE = """<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>boxy screen</title>
<link rel="icon" type="image/svg+xml" href="/logo.svg"><link rel="icon" type="image/png" href="/logo.png">
<link rel="apple-touch-icon" href="/logo.png">
<style>
:root{--bg:#0d0f14;--fg:#e8e8ea;--btn:#1d212b;--btn2:#2a3040;--acc:#fff}
body{margin:0;background:var(--bg);color:var(--fg);font:15px system-ui,sans-serif;display:flex;flex-direction:column;align-items:center}
h1{font-size:18px;font-weight:600;margin:14px 0 10px;display:flex;align-items:center;gap:10px}
h1 img{width:32px;height:32px}
#scr{width:min(calc(100vw - 32px),1280px);aspect-ratio:16/9;background:#000;border-radius:12px;object-fit:contain}
.pad{display:grid;grid-template-columns:repeat(3,64px);gap:8px;margin:16px}
.row{display:flex;gap:8px;flex-wrap:wrap;justify-content:center;margin:0 16px 24px}
button{background:var(--btn);color:var(--fg);border:0;border-radius:12px;height:56px;min-width:64px;font-size:16px;cursor:pointer}
button:active{background:var(--btn2)} .ok{background:var(--acc);color:#000;font-weight:700}
small{opacity:.55;margin:0 16px 16px;text-align:center}
</style></head><body>
<h1><img src="/logo.svg" alt="">boxy</h1>
<img id="scr" src="/stream.mjpg" alt="Kodi screen (nothing shown while the projector is off)">
<div class="pad">
 <span></span><button onclick="k('up')">&#9650;</button><span></span>
 <button onclick="k('left')">&#9664;</button><button class="ok" onclick="k('ok')">OK</button><button onclick="k('right')">&#9654;</button>
 <span></span><button onclick="k('down')">&#9660;</button><span></span>
</div>
<div class="row">
 <button onclick="k('back')">Back</button><button onclick="k('home')">Home</button>
 <button onclick="k('menu')">Menu</button><button onclick="k('info')">Info</button>
 <button onclick="k('playpause')">&#9199;</button><button onclick="k('stop')">&#9209;</button>
 <button onclick="k('voldown')">Vol&minus;</button><button onclick="k('volup')">Vol+</button><button onclick="k('mute')">Mute</button>
</div>
<small>Keyboard: arrows, Enter, Backspace/Esc, Space = play/pause. Fullscreen video itself is not shown.</small>
<script>
function k(a){fetch('/key/'+a,{method:'POST'})}
const map={ArrowUp:'up',ArrowDown:'down',ArrowLeft:'left',ArrowRight:'right',Enter:'ok',Backspace:'back',Escape:'back',' ':'playpause',c:'menu',i:'info',h:'home','+':'volup','-':'voldown'};
addEventListener('keydown',e=>{const a=map[e.key];if(a){e.preventDefault();k(a)}});
document.getElementById('scr').onerror=function(){setTimeout(()=>{this.src='/stream.mjpg?'+Date.now()},3000)};
</script></body></html>"""


def kodi(method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(KODI, data=body, headers={
        "Content-Type": "application/json", "Authorization": "Basic " + AUTH})
    urllib.request.urlopen(req, timeout=3).read()


def grab_cmd(fmt):
    return ["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "kmsgrab", "-framerate", FPS,
            "-device", "/dev/dri/card1", "-plane_id", PLANE, "-i", "-",
            "-vf", f"hwdownload,format={fmt},scale=1280:-2", "-q:v", "6", "-f", "mpjpeg", "-"]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def authorised(self):
        if self.headers.get("Authorization") == "Basic " + AUTH:
            return True
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="boxy"')
        self.end_headers()
        return False

    def do_GET(self):
        # icons without login: browsers often fetch the tab icon without credentials
        if self.path in LOGOS:
            path, ctype = LOGOS[self.path]
            try:
                data = open(path, "rb").read()
            except OSError:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Cache-Control", "max-age=86400")
            self.end_headers()
            self.wfile.write(data)
            return
        if not self.authorised():
            return
        if self.path.startswith("/stream.mjpg"):
            self.stream()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(PAGE.encode())

    def do_POST(self):
        if not self.authorised():
            return
        action = self.path.rsplit("/", 1)[-1]
        if action in ACTIONS:
            try:
                kodi(*ACTIONS[action])
            except Exception:
                pass
        self.send_response(204)
        self.end_headers()

    def stream(self):
        # the GUI plane's pixel format varies (XR24 / AR24): try both
        proc, first = None, b""
        for fmt in ("bgr0", "bgra"):
            proc = subprocess.Popen(grab_cmd(fmt), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            first = proc.stdout.read(64)
            if first:
                break
            proc.kill()
            proc = None
        if proc is None:
            self.send_error(503, "no picture (projector off?)")
            return
        self.send_response(200)
        self.send_header("Content-Type", "multipart/x-mixed-replace;boundary=ffmpeg")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        try:
            self.wfile.write(first)
            while True:
                chunk = proc.stdout.read(16384)
                if not chunk:
                    break
                self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            proc.kill()


ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
