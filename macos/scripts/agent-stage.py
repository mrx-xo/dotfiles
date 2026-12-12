#!/usr/bin/env python3
"""agent-stage: one fixed address where agents put what they want seen.

  agent-stage.py show <file|dir|url> [--title T] [--entry FILE] [--no-open]
  agent-stage.py serve
  agent-stage.py list

`show` copies a file or folder into the stage, or gives a local URL (a dev
server) a port from the live pool that `serve` forwards to it; either way it
makes it the current show, and puts the stage on the agent desktop with
agent-open unless a stage tab is already there.  `serve` is the launchd
job behind it.  The stage page follows the newest show by itself, so a
tab left open, on the desktop or a phone, always has the latest.

State lives in ~/.local/state/agent-stage and is per machine.  The server
binds to loopback only, the live pool included; reaching it from another
device is a matter of `tailscale serve`, never of binding wider.
"""

import argparse
import html
import hashlib
import json
import mimetypes
import os
import re
import select
import shutil
import socket
import socketserver
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
import struct
import zlib
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
PORT = int(os.environ.get("AGENT_STAGE_PORT", "8795"))
# The live pool: each shown local URL (a dev server) is reached through one of
# these ports, so several live shows work at once, in the stage's frame and
# from the phone.  Away from Casa's dev ranges (5180-5199, 8800-8819).
_first, _, _last = os.environ.get("AGENT_STAGE_LIVE_PORTS", "8830-8839").partition("-")
LIVE_PORTS = list(range(int(_first), int(_last or _first) + 1))
LOOPBACK = ("localhost", "127.0.0.1", "::1")
STATE = Path(os.environ.get("AGENT_STAGE_DIR", Path.home() / ".local/state/agent-stage"))
SHOWS = STATE / "shows"
BROWSER_PORT = int(os.environ.get("AGENT_BROWSER_PORT", "9333"))
KEEP = int(os.environ.get("AGENT_STAGE_KEEP", "50"))
# A live show whose server has been stopped this long is removed.
STOPPED_MINUTES = float(os.environ.get("AGENT_STAGE_STOPPED_MINUTES", "30"))
MAX_BYTES = int(os.environ.get("AGENT_STAGE_MAX_BYTES", str(300 * 1024 * 1024)))
SKIP_DIRS = {"node_modules", "__pycache__", ".git", ".venv", "venv"}
ENTRY_NAMES = ("index.html", "index.htm")


def local_origin():
    return f"http://127.0.0.1:{PORT}"


def slugify(text):
    slug = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return slug[:40] or "show"


def ignore_names(directory, names):
    """Keep dotfiles and dependency trees off the stage.

    A shown folder is readable by every device that can reach the stage,
    so anything hidden (.env, .git) stays behind.
    """
    return [n for n in names if n.startswith(".") or n in SKIP_DIRS]


def tree_size(path):
    total = 0
    for root, dirs, files in os.walk(path):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in SKIP_DIRS]
        for name in files:
            if not name.startswith("."):
                try:
                    total += (Path(root) / name).stat().st_size
                except OSError:
                    pass
    return total


def pick_entry(files_dir, wanted=None):
    if wanted:
        if not (files_dir / wanted).is_file():
            raise SystemExit(f"agent-show: --entry {wanted} is not in the shown folder")
        return wanted
    for name in ENTRY_NAMES:
        if (files_dir / name).is_file():
            return name
    pages = sorted(p.name for p in files_dir.iterdir() if p.suffix.lower() in (".html", ".htm"))
    if len(pages) == 1:
        return pages[0]
    return ""


def read_meta(show_dir):
    try:
        return json.loads((show_dir / "meta.json").read_text())
    except (OSError, ValueError):
        return None


def project_name(directory):
    """Name the project DIRECTORY belongs to: its repository, else the folder.

    This is the "who" on the stage: several agents show at once, and the
    directory an agent runs in is what tells them apart.  A linked worktree
    answers with its main repository, not its topic folder.
    """
    if not directory:
        return ""
    here = Path(directory)
    for folder in (here, *here.parents):
        marker = folder / ".git"
        if marker.is_dir():
            here = folder
            break
        if marker.is_file():
            try:
                parts = Path(marker.read_text().split(":", 1)[1].strip()).parts
                here = Path(*parts[:parts.index(".git")])
            except (OSError, IndexError, ValueError):
                here = folder
            break
    if here in (Path.home(), Path(here.anchor)):
        return ""
    return here.name.lstrip(".")


def all_shows():
    """Every show, newest first."""
    if not SHOWS.is_dir():
        return []
    shows = [m for m in (read_meta(d) for d in SHOWS.iterdir() if d.is_dir()) if m]
    for meta in shows:  # shows made before the project was recorded
        if "project" not in meta:
            meta["project"] = project_name(meta.get("cwd", ""))
    shows.sort(key=lambda m: m["id"], reverse=True)
    held = set()
    for meta in shows:  # a port has one holder, the newest show that names it
        if "port" in meta and (meta["port"] in held or meta["port"] not in LIVE_PORTS):
            del meta["port"]
        held.add(meta.get("port"))
    return shows


def live_target(meta):
    """(host, port) of the local server a link show points at, else None."""
    if meta.get("kind") != "link":
        return None
    try:
        url = urllib.parse.urlsplit(meta["url"])
        port = url.port or 80
    except ValueError:
        return None
    if url.scheme != "http" or url.hostname not in LOOPBACK:
        return None
    return url.hostname, port


def target_up(target):
    try:
        with socket.create_connection(target, timeout=0.5):
            return True
    except OSError:
        return False


def write_meta(meta):
    path = SHOWS / meta["id"] / "meta.json"
    scratch = path.with_name("meta.json.new")
    scratch.write_text(json.dumps(meta, indent=2))
    scratch.replace(path)


def give_port(show_id):
    """Give the show a port from the live pool and return it, else None.

    A free port first; with none free, the port of a show whose server has
    stopped; with every server running, the oldest holder's.
    """
    shows = all_shows()
    meta = next((m for m in shows if m["id"] == show_id), None)
    if not meta or not live_target(meta):
        return None
    if "port" in meta:
        return meta["port"]
    holders = sorted((m for m in shows if "port" in m), key=lambda m: m["id"])
    free = [p for p in LIVE_PORTS if p not in {m["port"] for m in holders}]
    if free:
        port = free[0]
    elif holders:
        loser = next((m for m in holders if not target_up(live_target(m))), holders[0])
        port = loser.pop("port")
        write_meta(loser)
    else:
        return None
    meta["port"] = port
    write_meta(meta)
    return port


def remove_show(show_id):
    """Take a show off the stage for good.  Returns whether it was there."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", show_id or ""):
        return False
    show_dir = SHOWS / show_id
    if not (show_dir / "meta.json").is_file():
        return False
    shutil.rmtree(show_dir, ignore_errors=True)
    return True


def stopped_shows():
    """Live shows whose server is not answering."""
    return [m for m in all_shows() if live_target(m) and not target_up(live_target(m))]


def clear_stopped():
    return [m["id"] for m in stopped_shows() if remove_show(m["id"])]


def sweep(now=None):
    """Remove live shows whose server has been stopped for STOPPED_MINUTES.

    A stopped show is only a notice saying so, and it holds a live port.  The
    wait is there because a dev server that is being restarted comes back.
    Returns the ids removed.
    """
    now = time.time() if now is None else now
    removed = []
    for meta in all_shows():
        target = live_target(meta)
        if not target:
            continue
        if target_up(target):
            if "stopped_at" in meta:
                del meta["stopped_at"]
                write_meta(meta)
        elif "stopped_at" not in meta:
            meta["stopped_at"] = now
            write_meta(meta)
        elif now - meta["stopped_at"] >= STOPPED_MINUTES * 60 and remove_show(meta["id"]):
            removed.append(meta["id"])
    return removed


def sweep_forever(every=30):
    while True:
        try:
            sweep()
        except Exception as error:  # the stage must outlive a bad show folder
            print(f"agent-stage: sweep failed: {error}", file=sys.stderr)
        time.sleep(every)


_NETLOCS = {}


def tailnet_netloc(port, max_age=300):
    """The host[:port] other devices use for local PORT, remembered a while."""
    at, netloc = _NETLOCS.get(port, (None, None))
    if at is None or time.monotonic() - at > max_age:
        origin = tailnet_origin(port)
        netloc = urllib.parse.urlsplit(origin).netloc.lower() if origin else None
        _NETLOCS[port] = (time.monotonic(), netloc)
    return netloc


def known_host(host, port):
    """Whether HOST is a name this machine really serves PORT under.

    The stage and its live ports answer on loopback, where any web page the
    browser has open can reach them: by a DNS name it points at 127.0.0.1,
    or by a cross-site request.  Such a request names the wrong host or
    origin, so both are checked before anything is served or forwarded.
    """
    host = (host or "").strip().lower()
    if not host:
        return False
    if host in (f"127.0.0.1:{port}", f"localhost:{port}", f"[::1]:{port}"):
        return True
    return host == tailnet_netloc(port) or host == tailnet_netloc(port, max_age=10)


def request_allowed(host, origin, port):
    """A request is allowed from a known host and, if it names one, a known origin."""
    if not known_host(host, port):
        return False
    if origin is None:
        return True
    try:
        return known_host(urllib.parse.urlsplit(origin.strip()).netloc, port)
    except ValueError:
        return False


def head_field(head, name):
    """The value of header NAME in a raw request head, else None."""
    for line in head.split(b"\r\n")[1:]:
        key, colon, value = line.partition(b":")
        if colon and key.strip().lower() == name:
            return value.strip().decode("latin-1")
    return None


def show_path(meta):
    """The path on the stage that displays META, or its URL for a link."""
    if meta["kind"] == "link":
        return meta["url"]
    return f"/s/{meta['id']}/{urllib.parse.quote(meta.get('entry', ''))}"


def prune():
    for meta in all_shows()[KEEP:]:
        shutil.rmtree(SHOWS / meta["id"], ignore_errors=True)


def create_show(target, title=None, entry=None):
    """Put TARGET on the stage and return its meta."""
    stamp = time.strftime("%Y%m%d-%H%M%S")
    is_url = re.match(r"^https?://", target) is not None
    if is_url:
        name = title or urllib.parse.urlparse(target).netloc
        meta = {"kind": "link", "url": target}
    else:
        source = Path(target).expanduser().resolve()
        if not source.exists():
            raise SystemExit(f"agent-show: no such file or folder: {target}")
        size = tree_size(source) if source.is_dir() else source.stat().st_size
        if size > MAX_BYTES:
            raise SystemExit(
                f"agent-show: {target} is {size // (1024 * 1024)} MB, over the "
                f"{MAX_BYTES // (1024 * 1024)} MB stage limit; show a smaller folder"
            )
        name = title or (source.parent.name if source.name in ENTRY_NAMES else source.name)
        meta = {"kind": "files", "source": str(source)}
    show_id = f"{stamp}-{slugify(name)}"
    show_dir = SHOWS / show_id
    suffix = 1
    while show_dir.exists():
        suffix += 1
        show_id = f"{stamp}-{slugify(name)}-{suffix}"
        show_dir = SHOWS / show_id
    files_dir = show_dir / "files"
    show_dir.mkdir(parents=True)
    if not is_url:
        if source.is_dir():
            shutil.copytree(source, files_dir, ignore=ignore_names)
            meta["entry"] = pick_entry(files_dir, entry)
        else:
            # A page usually needs its neighbours (CSS, scripts, images), so a
            # single HTML file brings its folder along; anything else is alone.
            if source.suffix.lower() in (".html", ".htm") and tree_size(source.parent) <= MAX_BYTES:
                shutil.copytree(source.parent, files_dir, ignore=ignore_names)
            else:
                files_dir.mkdir()
                shutil.copy2(source, files_dir / source.name)
            meta["entry"] = source.name
    meta.update(
        id=show_id,
        title=name,
        created=time.strftime("%Y-%m-%d %H:%M"),
        cwd=os.getcwd(),
        project=project_name(os.getcwd()),
    )
    (show_dir / "meta.json").write_text(json.dumps(meta, indent=2))
    prune()
    if live_target(meta):
        port = give_port(show_id)
        if port:
            meta["port"] = port
    return meta


def server_up():
    try:
        with urllib.request.urlopen(f"{local_origin()}/api/shows", timeout=1) as response:
            return response.status == 200
    except OSError:
        return False


def stage_tab_open():
    """True when the agent browser already has a tab on the stage."""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{BROWSER_PORT}/json/list", timeout=1) as response:
            tabs = json.load(response)
    except (OSError, ValueError):
        return False
    stage = f"{local_origin()}/"
    return any(
        tab.get("type") == "page"
        and tab.get("url", "").startswith(stage)
        and "/s/" not in tab.get("url", "")
        for tab in tabs
    )


def tailnet_origin(port=None):
    """The https origin other devices use for PORT (default: the stage's),
    when `tailscale serve` has one."""
    tailscale = shutil.which("tailscale") or "/usr/local/bin/tailscale"
    try:
        out = subprocess.run(
            [tailscale, "serve", "status", "--json"],
            capture_output=True, text=True, timeout=3, check=True,
        ).stdout
        config = json.loads(out or "{}")
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    target = f"http://127.0.0.1:{port or PORT}"
    for host_port, site in (config.get("Web") or {}).items():
        for handler in (site.get("Handlers") or {}).values():
            if handler.get("Proxy", "").rstrip("/") == target:
                host, _, port = host_port.rpartition(":")
                return f"https://{host}" if port == "443" else f"https://{host}:{port}"
    return None


BLANK_TABS = ("about:blank", "chrome://newtab/", "brave://newtab/")


def close_blank_tabs():
    """Close empty tabs in the agent browser once the stage tab is there.

    The agent browser keeps one tab so it always has a window, and that tab
    used to be a blank page.  Closing through the DevTools HTTP endpoint does
    not bring the browser forward.  Returns how many were closed.
    """
    base = f"http://127.0.0.1:{BROWSER_PORT}"
    try:
        with urllib.request.urlopen(f"{base}/json/list", timeout=1) as response:
            tabs = [t for t in json.load(response) if t.get("type") == "page"]
    except (OSError, ValueError):
        return 0
    blanks = [t for t in tabs if t.get("url") in BLANK_TABS]
    if len(blanks) == len(tabs):
        return 0  # never close the last tab: the window would go with it
    closed = 0
    for tab in blanks:
        try:
            urllib.request.urlopen(f"{base}/json/close/{tab['id']}", timeout=1).close()
            closed += 1
        except OSError:
            pass
    return closed


def icon_png(size):
    """The home-screen icon: a lit screen on its stand, drawn without assets."""
    bg, fg = (0x14, 0x14, 0x14), (0xD4, 0xA8, 0x5A)
    shapes = ((0.24, 0.28, 0.76, 0.60), (0.47, 0.60, 0.53, 0.70), (0.36, 0.70, 0.64, 0.74))
    rows = bytearray()
    for y in range(size):
        rows.append(0)
        v = (y + 0.5) / size
        for x in range(size):
            u = (x + 0.5) / size
            rows.extend(fg if any(a <= u < c and b <= v < d for a, b, c, d in shapes) else bg)

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(rows), 9))
            + chunk(b"IEND", b""))


MANIFEST = {
    "name": "Stage", "short_name": "Stage", "start_url": "/", "scope": "/",
    "display": "standalone", "background_color": "#141414", "theme_color": "#1c1c1c",
    "icons": [{"src": f"/icon-{n}.png", "sizes": f"{n}x{n}", "type": "image/png",
               "purpose": "any maskable"} for n in (192, 512)],
}
ICON_SIZES = (180, 192, 512)


def cmd_show(args):
    meta = create_show(args.target, args.title, args.entry)
    up = server_up()
    print(f"Shown: {meta['title']}")
    print(f"{local_origin()}/")
    remote = tailnet_origin()
    port = meta.get("port")
    if remote and (meta["kind"] == "files" or (port and tailnet_origin(port))):
        print(f"{remote}/")
    if port:
        print(f"(live on port {port}, from {meta['url']}; keep that server running)")
        if remote and not tailnet_origin(port):
            print(f"(not on the phone until: tailscale serve --bg --https={port} http://127.0.0.1:{port})")
    elif meta["kind"] == "link":
        print(f"(a link, not embedded: {meta['url']})")
    if not up:
        print("agent-show: the stage server is not running; start it with "
              "`launchctl kickstart gui/$(id -u)/com.marx.agent-stage`", file=sys.stderr)
        return 1
    if not args.no_open and not stage_tab_open():
        opened = subprocess.run([str(HERE / "agent-open"), f"{local_origin()}/"],
                                capture_output=True, text=True)
        if opened.returncode != 0:
            print(f"agent-show: agent-open failed: {opened.stderr.strip()}", file=sys.stderr)
            return 1
    if not args.no_open:
        close_blank_tabs()
    return 0


def cmd_list(_args):
    for meta in all_shows():
        print(f"{meta['created']}  {meta['id']}  {meta['title']}  {show_path(meta)}")
    return 0


def cmd_clear(args):
    if args.all:
        gone = [m["id"] for m in all_shows() if remove_show(m["id"])]
    elif args.ids:
        gone = [i for i in args.ids if remove_show(i)]
        for missing in sorted(set(args.ids) - set(gone)):
            print(f"agent-stage: no such show: {missing}", file=sys.stderr)
    else:
        gone = clear_stopped()
    print(f"Removed {len(gone)} show{'' if len(gone) == 1 else 's'}")
    for show_id in gone:
        print(f"  {show_id}")
    return 0 if gone or not args.ids else 1
    return 0


STAGE_PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Stage</title>
<meta name="theme-color" content="#1c1c1c">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<meta name="apple-mobile-web-app-title" content="Stage">
<link rel="manifest" href="/manifest.webmanifest">
<link rel="icon" href="/icon-192.png">
<link rel="apple-touch-icon" href="/icon-180.png">
<style>
  :root { color-scheme: dark; --bg: #141414; --bar: #1c1c1c; --line: #2e2e2e;
          --text: #e4e0d8; --dim: #8a857c; --accent: #d4a85a; }
  * { box-sizing: border-box; }
  html, body { height: 100%; margin: 0; background: var(--bg); color: var(--text);
               font: 14px/1.4 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
  body { display: flex; flex-direction: column; }
  header { display: flex; align-items: center; gap: 4px; padding: 6px 8px;
           padding-top: max(6px, env(safe-area-inset-top));
           background: var(--bar); border-bottom: 1px solid var(--line); }
  button, a.icon { width: 40px; height: 40px; flex: none; display: grid; place-items: center;
           background: none; border: 0; border-radius: 8px; color: var(--text);
           font-size: 20px; line-height: 1; cursor: pointer; text-decoration: none; }
  button:hover, a.icon:hover { background: #262626; }
  button:disabled { color: #4a4a4a; cursor: default; background: none; }
  button[aria-pressed="true"] { color: var(--accent); }
  button#latest { width: auto; min-width: 40px; padding: 0 10px; color: var(--accent);
           font-size: 15px; font-weight: 600; white-space: nowrap; }
  button#latest[hidden] { display: none; }
  .what { flex: 1; min-width: 0; padding: 0 6px; }
  .title { font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .when { color: var(--dim); font-size: 12px; white-space: nowrap; overflow: hidden;
          text-overflow: ellipsis; }
  #ctl { display: flex; gap: 6px; flex: none; align-items: center; }
  #ctl[hidden] { display: none; }
  #live { flex: none; margin-right: 2px; }
  #live[hidden] { display: none; }
  #ctl select, #live { appearance: none; -webkit-appearance: none; height: 32px; max-width: 18ch;
          padding: 0 26px 0 12px; border: 1px solid var(--line); border-radius: 16px;
          background: #232323 url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' fill='none' stroke='%238a857c' stroke-width='1.5'/%3E%3C/svg%3E") no-repeat right 10px center;
          color: var(--text); font: inherit; font-size: 13px; text-overflow: ellipsis; cursor: pointer; }
  #ctl select:hover, #live:hover { border-color: #4a4a4a; }
  @media (max-width: 640px) {
    header { flex-wrap: wrap; }
    #ctl { order: 9; flex: 1 1 100%; min-width: 0; padding: 2px 0 4px; }
    #ctl select { height: 36px; flex: 1 1 0; min-width: 0; max-width: none; }
  }
  main { flex: 1; min-height: 0; position: relative; }
  iframe { width: 100%; height: 100%; border: 0; background: #fff; display: block; }
  .card { height: 100%; display: grid; place-items: center; padding: 24px; text-align: center; }
  .card a { color: var(--accent); font-size: 16px; word-break: break-all; }
  .card p { color: var(--dim); max-width: 40ch; }
  .card.empty svg { width: 76px; height: 76px; color: var(--accent); }
  .card.empty h1 { margin: 12px 0 8px; font-size: 20px; font-weight: 600; }
  .card.empty p { margin: 0 auto 18px; font-size: 15px; line-height: 1.45; }
  .card.empty code { display: inline-block; margin-top: 10px; padding: 7px 11px; white-space: nowrap;
          border: 1px solid var(--line); border-radius: 8px; background: var(--bar); color: var(--text);
          font: 13px ui-monospace, SFMono-Regular, Menlo, monospace; }
  a.icon[aria-disabled="true"] { color: #4a4a4a; pointer-events: none; }
  nav { position: absolute; inset: 0; background: var(--bg); overflow: auto; padding: 8px; }
  nav[hidden] { display: none; }
  nav button.row { width: 100%; height: auto; display: block; text-align: left;
          padding: 10px 12px; font-size: 14px; border-radius: 8px; }
  nav button.row[aria-current="true"] { background: #232018; }
  nav .when { display: block; }
  nav .item { display: flex; align-items: stretch; gap: 4px; }
  nav .item button.row { flex: 1; min-width: 0; display: flex; flex-direction: column;
          align-items: flex-start; gap: 2px; }
  nav .item button.row .when { max-width: 100%; }
  nav .item button.rm { flex: none; width: 44px; height: auto; min-height: 44px; color: var(--dim); }
  nav .item button.rm svg { width: 18px; height: 18px; display: block; margin: auto; }
  nav .item button.rm:hover { color: var(--text); }
  nav .item button.rm.armed, nav button.sweep.armed { color: #141414; background: #e0705a; }
  nav .off { color: #e0705a; }
  nav .tools { display: flex; justify-content: flex-end; padding: 0 0 6px; }
  nav .tools[hidden] { display: none; }
  nav button.sweep { width: auto; height: 36px; padding: 0 14px; font-size: 13px; color: var(--text);
          border: 1px solid var(--line); border-radius: 18px; display: flex; gap: 8px; align-items: center; }
  nav button.sweep svg { width: 16px; height: 16px; }
</style>
</head>
<body>
<header>
  <button id="older" aria-label="Older show" title="Older show">&#8249;</button>
  <button id="newer" aria-label="Newer show" title="Newer show">&#8250;</button>
  <button id="latest" hidden></button>
  <div class="what"><div class="title" id="title">Stage</div>
    <div class="when" id="when"></div></div>
  <select id="live" hidden aria-label="Live shows" title="Live shows: each runs on its own port"></select>
  <div id="ctl" hidden></div>
  <button id="history" aria-label="History" title="History" aria-pressed="false">&#9776;</button>
  <a class="icon" id="pop" aria-label="Open this show in its own tab"
     title="Open this show in its own tab" target="_blank" rel="noopener">&#8599;</a>
</header>
<main>
  <div id="view" style="height:100%"></div>
  <nav id="list" hidden aria-label="Earlier shows"></nav>
</main>
<script>
const view = document.getElementById('view'), list = document.getElementById('list');
const title = document.getElementById('title'), when = document.getElementById('when');
const older = document.getElementById('older'), newer = document.getElementById('newer');
const history_ = document.getElementById('history'), pop = document.getElementById('pop');
const latest = document.getElementById('latest'), live = document.getElementById('live');
// `following` is the wish to see whatever is newest.  It is honoured only
// while the page is idle: a show that arrives while you are using this one
// waits behind the `latest` button instead of replacing it under your hands.
let shows = [], current = null, following = true;
// Choosing an older show pins it, but only against the shows that existed
// then: `pinnedAgainst` is the newest id at that moment.  A show that
// arrives later takes the screen once the page is idle, like any other.
// Without this a pin lasted for the life of the page, and a stage left on
// an old show stayed there for days while agents kept showing new work.
let pinnedAgainst = null;
// This page's build.  The server names its own on every answer; when they
// differ the page is stale (a phone keeps a home-screen app alive for days)
// and reloads itself once it is idle.
const VERSION = '__STAGE_VERSION__';
let lastActivity = 0, idleMs = 60000;
let loaded = false;  // the server has answered at least once

function touched() { lastActivity = Date.now(); }
function busy() { return !document.hidden && Date.now() - lastActivity < idleMs; }
// Events inside a frame never reach this document, and a show is a frame
// (often with frames of its own), so each reachable document is watched.
// Called on every poll, which also picks up frames a show adds later.
function watch(win) {
  let doc;
  try { doc = win.document; } catch (e) { return; }  // another origin
  if (doc && !doc.__stageWatched) {
    doc.__stageWatched = true;
    for (const type of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'touchstart', 'scroll'])
      doc.addEventListener(type, touched, {capture: true, passive: true});
  }
  for (let i = 0; i < win.frames.length; i++) watch(win.frames[i]);
}
// A show can hand its view switchers (device, screen, variant) to this bar.
// It marks their container `data-stage-controls`; each labelled group of
// toggle buttons inside, and each <select>, becomes a compact menu here, and
// the container is hidden in the show.  Opened on its own, outside the
// stage, the show keeps its controls.  Choosing here clicks the real button.
const ctl = document.getElementById('ctl');
const STATE = ['aria-pressed', 'aria-checked', 'aria-selected'];
let lifted = '';
function showDoc() {
  const frame = view.querySelector('iframe');
  try { return frame && frame.contentDocument; } catch (e) { return null; }  // another origin
}
function toggles(group) {
  return [...group.querySelectorAll('button, [role=radio], [role=tab]')]
    .filter(b => STATE.some(a => b.hasAttribute(a)));
}
function groupsIn(doc) {
  const found = [];
  for (const box of doc.querySelectorAll('[data-stage-controls]')) {
    const groups = [...box.querySelectorAll('[role=group], [role=radiogroup], [role=tablist], fieldset')]
      .filter(g => toggles(g).length > 1);
    if (!groups.length && toggles(box).length > 1) groups.push(box);
    for (const el of groups) found.push({el, items: () => toggles(el), on: b => STATE.some(a => b.getAttribute(a) === 'true')});
    for (const el of box.querySelectorAll('select')) found.push({el, select: true, items: () => [...el.options], on: o => o.selected});
  }
  return found.sort((a, b) => a.el.compareDocumentPosition(b.el) & 4 ? -1 : 1);  // page order
}
function nameOf(doc, el) {
  const named = (el.getAttribute('aria-labelledby') || '').split(' ').filter(Boolean)
    .map(id => doc.getElementById(id)).filter(Boolean).map(n => n.textContent.trim()).join(' ');
  if (named) return named;
  if (el.getAttribute('aria-label')) return el.getAttribute('aria-label');
  const legend = el.querySelector('legend');
  if (legend) return legend.textContent.trim();
  const forIt = el.id && doc.querySelector('label[for="' + CSS.escape(el.id) + '"]');
  return forIt ? forIt.textContent.trim() : '';
}
// A show with several parts to compare (drafts, directions, screens) marks
// each `data-stage-section="Name"`.  The bar then gets a menu that displays
// one part at a time, so a phone does not have to scroll past the others.
// A narrow screen starts on the first part; a wide one starts on all.
// `data-stage-sections="Label"` on their parent names the menu.
const picked = {};  // show id -> the one section displayed, '' for all
const narrow = matchMedia('(max-width: 640px)');
function sectionsIn(doc) {
  const names = [];
  for (const el of doc.querySelectorAll('[data-stage-section]')) {
    const name = el.getAttribute('data-stage-section').trim();
    if (name && !names.includes(name)) names.push(name);
  }
  if (names.length < 2) return null;
  const holder = doc.querySelector('[data-stage-sections]');
  return {name: (holder && holder.getAttribute('data-stage-sections')) || 'Section', names};
}
function styleIn(doc, id, text) {
  let style = doc.getElementById(id);
  if (!style) { style = doc.createElement('style'); style.id = id; doc.head.append(style); }
  if (style.textContent === text) return false;
  style.textContent = text;
  return true;
}
function lift() {
  const doc = showDoc();
  const ready = doc && doc.body && doc.head;
  const groups = ready ? groupsIn(doc) : [];
  const sections = ready ? sectionsIn(doc) : null;
  const state = groups.map(g => ({name: nameOf(doc, g.el),
    options: g.items().map(o => o.textContent.trim()), value: g.items().findIndex(g.on)}));
  if (groups.length) styleIn(doc, 'stage-lifted', '[data-stage-controls] { display: none !important; }');
  if (sections) {
    if (!(current in picked) || (picked[current] && !sections.names.includes(picked[current])))
      picked[current] = narrow.matches ? sections.names[0] : '';
    const only = picked[current];
    const rule = only ? '[data-stage-section]:not([data-stage-section="' + CSS.escape(only) +
      '"]) { display: none !important; }' : '';
    // A page that sizes things to their container measured the hidden parts
    // as zero wide; a resize event has it measure again.
    if (styleIn(doc, 'stage-section', rule)) doc.defaultView.dispatchEvent(new Event('resize'));
    state.unshift({name: sections.name, options: ['All', ...sections.names],
                   value: only ? sections.names.indexOf(only) + 1 : 0, sections: true});
  }
  if ((groups.length || sections) && !doc.__stageObserved) {
    doc.__stageObserved = true;
    new MutationObserver(lift).observe(doc.body,
      {subtree: true, childList: true, attributes: true, attributeFilter: STATE});
  }
  const shift = sections ? 1 : 0;
  const key = current + JSON.stringify(state);
  if (key === lifted) return;
  lifted = key;
  ctl.hidden = !state.length;
  ctl.replaceChildren(...state.map((g, n) => {
    const menu = document.createElement('select');
    menu.title = g.name; menu.setAttribute('aria-label', g.name || 'View');
    let holder = menu;
    if (g.name) { holder = document.createElement('optgroup'); holder.label = g.name; menu.append(holder); }
    g.options.forEach((text, i) => holder.append(new Option(text, i, false, i === g.value)));
    menu.onchange = g.sections
      ? () => { picked[current] = sections.names[Number(menu.value) - 1] || ''; lift(); }
      : () => choose(n - shift, Number(menu.value));
    return menu;
  }));
}
function choose(n, i) {
  const doc = showDoc(), g = doc && groupsIn(doc)[n];
  if (!g) return;
  if (g.select) {
    g.el.selectedIndex = i;
    for (const type of ['input', 'change']) g.el.dispatchEvent(new Event(type, {bubbles: true}));
  } else if (g.items()[i]) g.items()[i].click();
  lift();
}
function label(show) { return (show.project ? show.project + ' \\u00b7 ' : '') + show.created; }

// A live show is reached through its own port on whatever host this page
// came from, so it frames here and loads on the phone alike.
function src(show) {
  if (show.port) {
    const u = new URL(show.url);
    return location.protocol + '//' + location.hostname + ':' + show.port + u.pathname + u.search + u.hash;
  }
  return show.kind === 'link' ? show.url : '/s/' + show.id + '/' + encodeURIComponent(show.entry || '');
}
function card(url, text) {
  const box = document.createElement('div'); box.className = 'card';
  const inner = document.createElement('div');
  const a = document.createElement('a'); a.href = url; a.textContent = url;
  a.target = '_blank'; a.rel = 'noopener';
  const p = document.createElement('p'); p.textContent = text;
  inner.append(a, p); box.append(inner); view.replaceChildren(box);
}
// A live show that lost its port to a newer one asks for a port again.
const refused = new Set();
async function claim(show) {
  try {
    const reply = await fetch('/api/live/' + encodeURIComponent(show.id), {method: 'POST'});
    if (!reply.ok) refused.add(show.id);
  } catch (e) { refused.add(show.id); }
  delete view.dataset.id; poll(true);
}
// The live menu: every show that holds a port, to move between them.
function liveMenu() {
  const lives = shows.filter(s => s.port);
  live.hidden = !lives.length || (lives.length === 1 && lives[0].id === current);
  const group = document.createElement('optgroup'); group.label = 'Live shows';
  if (!lives.some(s => s.id === current)) {
    const none = new Option('Live \u00b7 ' + lives.length, '', true, true); none.hidden = true; group.append(none);
  }
  for (const s of lives)
    group.append(new Option((s.up ? '\u25cf ' : '\u25cb ') + s.title + (s.up ? '' : ' (stopped)') + ' \u00b7 ' + s.port,
                            s.id, false, s.id === current));
  live.replaceChildren(group);
  const stopped = shows.filter(s => s.stopped).length;
  if (stopped) {
    const tidy = document.createElement('optgroup'); tidy.label = 'Tidy up';
    tidy.append(new Option('Remove ' + stopped + ' stopped', '__clear'));
    live.append(tidy);
  }
}
live.onchange = async () => {
  if (live.value === '__clear') { try { await clearStopped(); } catch (e) {} poll(true); }
  else if (live.value) go(live.value);
};
// Removing a show takes two presses: the first arms the button for a few
// seconds, the second removes.  A show is gone for good, and a slip of the
// thumb on a phone should not cost one.
const TRASH = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" ' +
  'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 7h16M10 11v6M14 11v6' +
  'M6 7l1 12a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1l1-12M9 7V4h6v3"/></svg>';
let armed = null;  // {key, timer}
function twoPress(button, key, ask, plain, act) {
  const on = armed && armed.key === key;
  button.classList.toggle('armed', on);
  button.title = on ? ask : plain; button.setAttribute('aria-label', on ? ask : plain);
  button.onclick = async () => {
    if (armed && armed.key === key) {
      clearTimeout(armed.timer); armed = null;
      try { await act(); } catch (e) {}
      poll(true);
    } else {
      if (armed) clearTimeout(armed.timer);
      armed = {key, timer: setTimeout(() => { armed = null; render(); }, 4000)};
      render();
    }
  };
}
// What the stage shows when there is nothing on it: that this is expected,
// that the next show arrives by itself, and how one gets here.  The screen
// in the drawing is an outline, the app icon's lit screen switched off.
function emptyState() {
  const box = document.createElement('div'); box.className = 'card empty';
  box.innerHTML = '<div><svg viewBox="0 0 100 100" aria-hidden="true">' +
    '<rect x="22" y="26" width="56" height="36" rx="3" fill="none" stroke="currentColor" stroke-width="3"/>' +
    '<rect x="47" y="62" width="6" height="10" fill="currentColor"/>' +
    '<rect x="35" y="72" width="30" height="4" rx="2" fill="currentColor"/></svg>' +
    '<h1>Nothing on the stage</h1>' +
    '<p>The next thing an agent shows appears here by itself, on every device that has the stage open.</p>' +
    '<p>Ask an agent to show you its work, or run<br><code>agent-show &lt;file | folder | url&gt;</code></p></div>';
  return box;
}
function removeShow(id) { return fetch('/api/shows/' + encodeURIComponent(id), {method: 'DELETE'}); }
function clearStopped() { return fetch('/api/shows?stopped=1', {method: 'DELETE'}); }
function render() {
  liveMenu();
  const i = shows.findIndex(s => s.id === current);
  const show = shows[i];
  older.disabled = i < 0 || i >= shows.length - 1;
  newer.disabled = i <= 0;
  history_.disabled = !show;
  if (!show) {
    // Before the first answer from the server the stage is not known to be
    // empty, so nothing is claimed yet.
    title.textContent = 'Stage'; when.textContent = loaded ? 'Nothing shown' : '';
    latest.hidden = true; following = true;
    pop.removeAttribute('href'); pop.setAttribute('aria-disabled', 'true');
    list.replaceChildren(); toggle(false);
    if (loaded && view.dataset.id !== 'empty') { view.dataset.id = 'empty'; view.replaceChildren(emptyState()); }
    return;
  }
  pop.removeAttribute('aria-disabled');
  title.textContent = show.title;
  when.textContent = label(show);
  latest.hidden = i <= 0;
  latest.textContent = '\\u00bb ' + i;
  const hint = i > 0 ? 'Jump to the newest show: ' + shows[0].title + ' (' + i + ' newer)' : '';
  latest.title = hint; latest.setAttribute('aria-label', hint);
  pop.href = src(show);
  const shown = show.id + ':' + (show.port || '');
  if (view.dataset.id !== shown) {
    view.dataset.id = shown;
    if (show.kind === 'link' && !show.live) {
      card(show.url, 'A page outside this machine. It opens in its own tab.');
    } else if (show.kind === 'link' && !show.port && refused.has(show.id)) {
      card(show.url, 'No live port is free for this show. It opens on the machine that showed it.');
    } else if (show.kind === 'link' && !show.port) {
      card(show.url, 'Bringing this live show back\u2026'); claim(show);
    } else {
      const frame = document.createElement('iframe'); frame.src = src(show);
      frame.title = show.title; frame.addEventListener('load', lift); view.replaceChildren(frame);
    }
  }
  const stopped = shows.filter(s => s.stopped).length;
  const tools = document.createElement('div'); tools.className = 'tools'; tools.hidden = !stopped;
  const sweep = document.createElement('button'); sweep.className = 'sweep';
  sweep.innerHTML = TRASH; sweep.append(stopped + ' stopped');
  twoPress(sweep, '*stopped', 'Press again to remove ' + stopped + ' stopped live shows',
           'Remove the ' + stopped + ' live shows whose server has stopped', clearStopped);
  tools.append(sweep);
  list.replaceChildren(tools, ...shows.map(s => {
    const item = document.createElement('div'); item.className = 'item';
    const b = document.createElement('button'); b.className = 'row';
    b.setAttribute('aria-current', s.id === current);
    b.textContent = s.title;
    const w = document.createElement('span'); w.className = 'when'; w.textContent = label(s);
    if (s.stopped) { const off = document.createElement('span'); off.className = 'off';
      off.textContent = ' - stopped'; w.append(off); }
    b.append(w);
    b.onclick = () => { go(s.id); toggle(false); };
    const rm = document.createElement('button'); rm.className = 'rm'; rm.innerHTML = TRASH;
    twoPress(rm, s.id, 'Press again to remove: ' + s.title, 'Remove this show', () => removeShow(s.id));
    item.append(b, rm);
    return item;
  }));
  lift();
}
function go(id) {
  current = id; following = shows.length > 0 && shows[0].id === id;
  pinnedAgainst = shows.length ? shows[0].id : null;
  render();
}
function toggle(open) {
  list.hidden = !open; history_.setAttribute('aria-pressed', open);
}
older.onclick = () => { const i = shows.findIndex(s => s.id === current); if (shows[i + 1]) go(shows[i + 1].id); };
newer.onclick = () => { const i = shows.findIndex(s => s.id === current); if (shows[i - 1]) go(shows[i - 1].id); };
history_.onclick = () => toggle(list.hidden);
latest.onclick = () => { if (shows.length) go(shows[0].id); };
async function poll(force) {
  try {
    const answer = await fetch('/api/shows', {cache: 'no-store'});
    const build = answer.headers.get('X-Stage-Version');
    if (build && build !== VERSION && !busy() && sessionStorage.getItem('stage-reloaded') !== build) {
      sessionStorage.setItem('stage-reloaded', build);  // once per build: never a reload loop
      location.reload(); return;
    }
    const next = await answer.json();
    const mark = list => JSON.stringify(list.map(s => [s.id, s.port, s.up, s.stopped]));
    const changed = force === true || mark(next) !== mark(shows);
    shows = next; loaded = true;
    watch(window); lift();
    const newest = shows.length ? shows[0].id : null;
    const gone = !shows.some(s => s.id === current);
    // Ids begin with their timestamp, so a later show compares greater.
    const arrived = !following && newest !== null && pinnedAgainst !== null && newest > pinnedAgainst;
    const jump = gone || ((following || arrived) && current !== newest && !busy());
    if (jump) { current = newest; following = true; }
    if (jump || changed) render();
  } catch (e) {}
}
poll(); setInterval(poll, 2000);
document.addEventListener('visibilitychange', () => { if (!document.hidden) poll(); });
</script>
</body>
</html>
"""


# Names this build of the page, so an open page can tell it has been replaced.
PAGE_VERSION = hashlib.sha1(STAGE_PAGE.encode()).hexdigest()[:12]


class Handler(BaseHTTPRequestHandler):
    server_version = "agent-stage"

    def log_message(self, fmt, *args):
        pass

    def send_body(self, body, content_type, status=HTTPStatus.OK):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Stage-Version", PAGE_VERSION)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET()

    def stranger(self):
        """Refuse a request that did not come through one of the stage's names."""
        if request_allowed(self.headers.get("Host"), self.headers.get("Origin"),
                           self.server.server_address[1]):
            return False
        self.send_body(b"Not a stage address", "text/plain", HTTPStatus.FORBIDDEN)
        return True

    def do_DELETE(self):
        """DELETE /api/shows/<id> removes that show; /api/shows?stopped=1
        removes every live show whose server has stopped."""
        if self.stranger():
            return None
        url = urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(url.path)
        one = re.fullmatch(r"/api/shows/([^/]+)", path)
        if one:
            removed = [one.group(1)] if remove_show(one.group(1)) else []
        elif path == "/api/shows" and urllib.parse.parse_qs(url.query).get("stopped") == ["1"]:
            removed = clear_stopped()
        else:
            return self.send_body(b"Not found", "text/plain", HTTPStatus.NOT_FOUND)
        status = HTTPStatus.OK if removed or not one else HTTPStatus.NOT_FOUND
        return self.send_body(json.dumps({"removed": removed}).encode(), "application/json", status)

    def do_GET(self):
        if self.stranger():
            return None
        path = urllib.parse.unquote(urllib.parse.urlparse(self.path).path)
        if path == "/":
            return self.send_body(STAGE_PAGE.replace("__STAGE_VERSION__", PAGE_VERSION).encode(),
                                  "text/html; charset=utf-8")
        if path == "/manifest.webmanifest":
            return self.send_body(json.dumps(MANIFEST).encode(), "application/manifest+json")
        icon = re.fullmatch(r"/icon-(\d+)\.png", path)
        if icon and int(icon.group(1)) in ICON_SIZES:
            return self.send_body(icon_png(int(icon.group(1))), "image/png")
        if path == "/api/shows":
            shows = all_shows()
            for meta in shows:
                if live_target(meta):
                    meta["live"] = True
                    up = target_up(live_target(meta))
                    meta["stopped"] = not up
                    if "port" in meta:
                        meta["up"] = up
            return self.send_body(json.dumps(shows).encode(), "application/json")
        if path == "/latest":
            shows = all_shows()
            self.send_response(HTTPStatus.FOUND)
            self.send_header("Location", show_path(shows[0]) if shows else "/")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return None
        match = re.match(r"^/s/([^/]+)(/.*)?$", path)
        if match:
            return self.serve_show(match.group(1), match.group(2))
        return self.send_body(b"Not found", "text/plain", HTTPStatus.NOT_FOUND)

    def do_POST(self):
        """POST /api/live/<id>: give that show a live port (it had lost its own)."""
        if self.stranger():
            return None
        match = re.fullmatch(r"/api/live/([^/]+)", urllib.parse.unquote(urllib.parse.urlparse(self.path).path))
        port = give_port(match.group(1)) if match else None
        status = HTTPStatus.OK if port else HTTPStatus.CONFLICT
        return self.send_body(json.dumps({"port": port}).encode(), "application/json", status)

    def serve_show(self, show_id, rest):
        root = (SHOWS / show_id / "files").resolve()
        if rest is None:
            self.send_response(HTTPStatus.MOVED_PERMANENTLY)
            self.send_header("Location", f"/s/{urllib.parse.quote(show_id)}/")
            self.end_headers()
            return
        target = (root / rest.lstrip("/")).resolve()
        if not root.is_dir() or not target.is_relative_to(root) or not target.is_relative_to(SHOWS.resolve()):
            return self.send_body(b"Not found", "text/plain", HTTPStatus.NOT_FOUND)
        if target.is_dir():
            for name in ENTRY_NAMES:
                if (target / name).is_file():
                    target = target / name
                    break
            else:
                return self.send_listing(target, root)
        if not target.is_file():
            return self.send_body(b"Not found", "text/plain", HTTPStatus.NOT_FOUND)
        content_type = mimetypes.guess_type(target.name)[0] or "application/octet-stream"
        if content_type.startswith("text/") or content_type in ("application/javascript", "application/json"):
            content_type += "; charset=utf-8"
        return self.send_body(target.read_bytes(), content_type)

    def send_listing(self, directory, root):
        rows = "".join(
            f'<li><a href="{html.escape(urllib.parse.quote(p.name))}{"/" if p.is_dir() else ""}">'
            f'{html.escape(p.name)}{"/" if p.is_dir() else ""}</a></li>'
            for p in sorted(directory.iterdir())
        )
        page = (
            '<!doctype html><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            "<style>body{font:15px/1.8 -apple-system,sans-serif;padding:16px}</style>"
            f"<ul>{rows}</ul>"
        )
        self.send_body(page.encode(), "text/html; charset=utf-8")


LIVE_NOTE = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">%s<title>%s</title>
<style>html { color-scheme: dark; background: #141414; color: #e4e0d8;
  font: 15px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; }
body { min-height: 90vh; display: grid; place-items: center; text-align: center; padding: 24px; margin: 0; }
h1 { font-size: 18px; margin: 0 0 8px; } p { color: #8a857c; max-width: 44ch; margin: 0 auto; }
code { color: #d4a85a; word-break: break-all; }</style></head>
<body><div><h1>%s</h1><p>%s</p></div></body></html>"""


def rewrite_head(head, netloc):
    """A request head as the dev server expects it: its own Host and Origin.

    Dev servers refuse hosts and origins they do not know, and the stage (or
    the tailnet name on the phone) is one.  A plain request is also made the
    only one on its connection, so each request passes through here; an
    upgrade (hot reload's socket) keeps its Connection header and stays open.
    """
    lines = head.split(b"\r\n")
    names = [line.partition(b":")[0].strip().lower() for line in lines[1:]]
    upgrade = b"upgrade" in names
    origin = b"http://" + netloc
    out = [lines[0]]
    for name, line in zip(names, lines[1:]):
        if name == b"host":
            line = b"Host: " + netloc
        elif name == b"origin":
            line = b"Origin: " + origin
        elif name == b"referer":
            line = b"Referer: " + re.sub(rb"^https?://[^/]+", origin, line.partition(b":")[2].strip())
        elif name == b"connection" and not upgrade:
            continue
        out.append(line)
    if not upgrade:
        out.append(b"Connection: close")
    return b"\r\n".join(out) + b"\r\n\r\n"


class LiveProxy(socketserver.BaseRequestHandler):
    """One live port: forwards to the server of the show that holds it."""

    def note(self, status, heading, detail, refresh=False):
        again = '<meta http-equiv="refresh" content="3">' if refresh else ""
        body = (LIVE_NOTE % (again, heading, heading, detail)).encode()
        self.request.sendall(
            f"HTTP/1.1 {status.value} {status.phrase}\r\nContent-Type: text/html; charset=utf-8\r\n"
            f"Content-Length: {len(body)}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".encode() + body)

    def handle(self):
        client = self.request
        client.settimeout(30)
        try:
            data = b""
            while b"\r\n\r\n" not in data:
                chunk = client.recv(65536)
                if not chunk or len(data) > 1 << 20:
                    return
                data += chunk
            head, _, rest = data.partition(b"\r\n\r\n")
            port = self.server.server_address[1]
            # Checked before the head is rewritten: rewriting gives the dev
            # server the Host and Origin it trusts, so a request from another
            # site must not get this far.
            if not request_allowed(head_field(head, b"host"), head_field(head, b"origin"), port):
                return self.note(HTTPStatus.FORBIDDEN, "Not a stage address",
                                 "This port serves a live show only under the stage's own addresses.")
            meta = next((m for m in all_shows() if m.get("port") == port), None)
            if not meta:
                return self.note(HTTPStatus.NOT_FOUND, "No show on this port",
                                 "The show that used it has moved on. Pick a show from the stage.")
            try:
                upstream = socket.create_connection(live_target(meta), timeout=3)
            except OSError:
                return self.note(
                    HTTPStatus.BAD_GATEWAY, "This show's server has stopped",
                    "It ran at <code>%s</code>%s. Start it again and this page reloads itself." % (
                        html.escape(meta["url"]),
                        " from <code>%s</code>" % html.escape(meta["cwd"]) if meta.get("cwd") else ""),
                    refresh=True)
            with upstream:
                netloc = urllib.parse.urlsplit(meta["url"]).netloc.encode()
                upstream.sendall(rewrite_head(head, netloc) + rest)
                while True:
                    ready, _, _ = select.select([client, upstream], [], [], 600)
                    if not ready:
                        return
                    for source in ready:
                        chunk = source.recv(65536)
                        if not chunk:
                            return
                        (upstream if source is client else client).sendall(chunk)
        except OSError:
            return


class LiveServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def cmd_serve(_args):
    SHOWS.mkdir(parents=True, exist_ok=True)
    for port in LIVE_PORTS:
        try:
            live = LiveServer(("127.0.0.1", port), LiveProxy)
        except OSError as error:
            print(f"agent-stage: live port {port} is unavailable: {error}", file=sys.stderr)
            continue
        threading.Thread(target=live.serve_forever, daemon=True).start()
    threading.Thread(target=sweep_forever, daemon=True).start()
    ThreadingHTTPServer.allow_reuse_address = True
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.daemon_threads = True
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog="agent-stage")
    sub = parser.add_subparsers(dest="command", required=True)
    show = sub.add_parser("show", help="put a file, folder or URL on the stage")
    show.add_argument("target")
    show.add_argument("--title", help="name shown on the stage (default: the file or folder name)")
    show.add_argument("--entry", help="page to open inside a folder (default: index.html)")
    show.add_argument("--no-open", action="store_true", help="do not open the stage in the agent browser")
    show.set_defaults(func=cmd_show)
    sub.add_parser("serve", help="run the stage server").set_defaults(func=cmd_serve)
    sub.add_parser("list", help="list shows, newest first").set_defaults(func=cmd_list)
    clear = sub.add_parser("clear", help="remove shows (default: live shows whose server has stopped)")
    clear.add_argument("ids", nargs="*", help="show ids from `list`")
    clear.add_argument("--all", action="store_true", help="remove every show")
    clear.set_defaults(func=cmd_clear)
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
