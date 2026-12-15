#!/usr/bin/env python3
"""agent-stage: one fixed address where agents put what they want seen.

  agent-stage.py show <file|dir|url> [--title T] [--entry FILE] [--no-open]
  agent-stage.py serve
  agent-stage.py list

`show` copies a file or folder into the stage, or gives a local URL (a dev
server) a port from the live pool that `serve` forwards to it; either way it
registers a library entry, and puts the stage on the agent desktop with
agent-open unless a stage tab is already there.  `serve` is the launchd
job behind it.  The stage page preserves the selected show, so a
tab keeps the chosen work and offers new arrivals without replacing it.

State lives in ~/.local/state/agent-stage and is per machine.  The server
binds to loopback only, the live pool included; reaching it from another
device is a matter of `tailscale serve`, never of binding wider.
"""

import argparse
import fcntl
import functools
import uuid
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
sys.path.insert(0, str(HERE))
import agent_stage_registry as registry
import agent_stage_runtime as runtime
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
MAX_BYTES = int(os.environ.get("AGENT_STAGE_MAX_BYTES", str(300 * 1024 * 1024)))
SKIP_DIRS = {"node_modules", "__pycache__", ".git", ".venv", "venv"}
ENTRY_NAMES = ("index.html", "index.htm")


_STATE_LOCK = threading.RLock()
_LOCK_DEPTH = threading.local()


def serialized(fn):
    @functools.wraps(fn)
    def run(*args, **kwargs):
        with _STATE_LOCK:
            if getattr(_LOCK_DEPTH, 'active', False):
                return fn(*args, **kwargs)
            STATE.mkdir(parents=True, exist_ok=True)
            with (STATE / 'registry.lock').open('a') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                _LOCK_DEPTH.active = True
                try:
                    return fn(*args, **kwargs)
                finally:
                    _LOCK_DEPTH.active = False
                    fcntl.flock(lock, fcntl.LOCK_UN)
    return run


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
        if not (files_dir / wanted).resolve().is_relative_to(files_dir.resolve()) or not (files_dir / wanted).is_file():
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


def publisher_label(explicit=None):
    """Capture the caller's pane label without changing any Emacs session.

    Process ancestry identifies the actual publishing agent when several agents
    share a project. Unavailable Emacs must not prevent a Stage submission.
    """
    supplied = explicit if explicit is not None else os.environ.get("AGENT_STAGE_AGENT_LABEL")
    if supplied is not None:
        label = " ".join(supplied.split())
        if not label:
            raise SystemExit("agent-show: agent label must be nonempty")
        return label[:200]
    expression = r'''(progn (require 'map) (require 'json)
      (json-encode
        (catch 'publisher
          (let ((pid __PID__) (depth 0))
            (while (and (integerp pid) (> pid 1) (< depth 40))
              (dolist (buffer (buffer-list))
                (with-current-buffer buffer
                  (when (and (local-variable-p 'agent-shell--state)
                             agent-shell--state)
                    (let ((process (map-elt (map-elt agent-shell--state :client) :process)))
                      (when (and (processp process) (equal pid (process-id process)))
                        (throw 'publisher
                          (substring-no-properties
                            (if (fboundp 'major-pane--tab-label)
                                (major-pane--tab-label buffer)
                              (buffer-name buffer)))))))))
              (setq pid (alist-get 'ppid (process-attributes pid)) depth (1+ depth)))))))'''.replace("__PID__", str(os.getpid()))
    try:
        result = subprocess.run(["emacsclient", "--eval", expression],
                                capture_output=True, text=True, timeout=2)
        if result.returncode:
            return None
        label = json.loads(json.loads(result.stdout))
        return " ".join(label.split())[:200] if isinstance(label, str) and label.strip() else None
    except (OSError, subprocess.TimeoutExpired, ValueError, TypeError):
        return None


def project_name(directory):
    """Name the project DIRECTORY belongs to: its repository, else the folder.

    This groups related work; publisher attribution separately identifies the
    submitting conversation. A linked worktree answers with its main repository,
    not its topic folder.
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


@serialized
def all_shows():
    """Every show, newest first."""
    if not SHOWS.is_dir():
        return []
    shows = [m for m in (read_meta(d) for d in SHOWS.iterdir() if d.is_dir() and not d.name.startswith(".")) if m]
    for meta in shows:  # shows made before the project was recorded
        if "project" not in meta:
            meta["project"] = project_name(meta.get("cwd", ""))
    for meta in shows:
        if 'identity' not in meta or 'views' not in meta:
            meta.setdefault('views', registry.discovered_views(SHOWS / meta['id'] / 'files', meta.get('entry', '')) if meta['kind'] == 'files' else [])
            registry.enrich(meta, STATE)
            write_meta(meta)
    shows.sort(key=lambda m: (m.get('published_ns', 0) or int(time.mktime(time.strptime(m['id'][:15], '%Y%m%d-%H%M%S')) * 1e9), m['id']), reverse=True)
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


def checkout_context(directory):
    """Resolve an actual checkout, independent of the publishing conversation."""
    if not directory:
        return None
    try:
        def git(*args):
            result = subprocess.run(["git", "-C", str(directory), *args],
                                    capture_output=True, text=True, timeout=2)
            return result.stdout.strip() if result.returncode == 0 else ""
        root = git("rev-parse", "--show-toplevel")
        if not root:
            return None
        branch = git("symbolic-ref", "--quiet", "--short", "HEAD")
        if not branch:
            head = git("rev-parse", "--short", "HEAD")
            branch = "Detached at " + head if head else "Unknown branch"
        return {"path": str(Path(root).resolve()), "branch": branch}
    except (OSError, subprocess.TimeoutExpired):
        return None


def server_checkout(port):
    """Read current local listener ownership; never infer it from a show cwd.

    Ambiguous/missing process information remains unknown. Results are shared
    only within an API response so port reuse cannot preserve stale ownership.
    """
    try:
        listeners = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-iTCP:" + str(port),
                                    "-sTCP:LISTEN", "-Fp"], capture_output=True, text=True, timeout=1)
        pids = {line[1:] for line in listeners.stdout.splitlines()
                if line.startswith("p") and line[1:].isdigit()}
        if listeners.returncode or not pids:
            return None
        directories = subprocess.run(["/usr/sbin/lsof", "-a", "-p", ",".join(sorted(pids)),
                                      "-d", "cwd", "-Fn"], capture_output=True, text=True, timeout=1)
        paths = [line[1:] for line in directories.stdout.splitlines() if line.startswith("n")]
        if directories.returncode or len(paths) != len(pids):
            return None
        contexts = [checkout_context(path) for path in set(paths)]
        if contexts and contexts[0] and all(c == contexts[0] for c in contexts):
            return contexts[0]
    except (OSError, subprocess.TimeoutExpired):
        pass
    return None


def target_up(target):
    try:
        with socket.create_connection(target, timeout=0.5):
            return True
    except OSError:
        return False


@serialized
def write_meta(meta):
    path = SHOWS / meta["id"] / "meta.json"
    scratch = path.with_name("meta.json.new")
    scratch.write_text(json.dumps(meta, indent=2))
    scratch.replace(path)


@serialized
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


@serialized
def remove_show(show_id):
    """Take a show off the stage for good.  Returns whether it was there."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", show_id or ""):
        return False
    show_dir = SHOWS / show_id
    if not (show_dir / "meta.json").is_file():
        return False
    meta = read_meta(show_dir)
    recipe = meta.get('runtime') if meta else None
    if recipe and not any(m['id'] != show_id and m.get('runtime', {}).get('id') == recipe['id'] for m in all_shows()):
        runtime.cleanup(STATE, recipe)
    shutil.rmtree(show_dir)
    return True


@serialized
def remove_group(group_id):
    """Remove every saved revision of one show under the writer lock."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", group_id or ""):
        return []
    members = [m["id"] for m in all_shows() if (m.get("group") or m["id"]) == group_id]
    return [show_id for show_id in members if remove_show(show_id)]


@serialized
def runtime_action(show_id, action):
    meta = next((m for m in all_shows() if m['id'] == show_id), None)
    if not meta or not meta.get('runtime'):
        raise ValueError('This show has no managed preview server.')
    result = runtime.action(STATE, meta['runtime'], action)
    if action != 'stop':
        give_port(show_id)
    return result


@serialized
def retire_group(group_id, event, evidence):
    if event not in ('dev','production','superseded') or not isinstance(evidence,str) or not evidence.strip():
        raise ValueError('Retirement requires a milestone and nonempty verification evidence.')
    members = [m for m in all_shows() if m.get('group',m['id']) == group_id]
    if not members:
        return []
    for meta in members:
        life = meta.get('lifecycle', {})
        condition = life.get('retire_after','manual')
        if life.get('retain') or not (condition == event or (condition == 'dev' and event == 'production')):
            raise ValueError('This group includes a retained preview or a different retirement condition.')
    # Stop all exclusive jobs before removing any references; a stop failure
    # leaves the complete group available for diagnosis and retry.
    ids = {m['id'] for m in members}
    remaining = {m.get('runtime',{}).get('id') for m in all_shows() if m['id'] not in ids}
    recipes = {m['runtime']['id']:m['runtime'] for m in members if m.get('runtime')}
    for key, recipe in recipes.items():
        if key not in remaining:
            runtime.cleanup(STATE, recipe)
    receipt = {'group':group_id,'event':event,'evidence':evidence.strip(),
               'retired_at':time.strftime('%Y-%m-%d %H:%M:%S'), 'shows':members}
    receipts = STATE / 'retired'
    receipts.mkdir(parents=True, exist_ok=True)
    pending = receipts / (uuid.uuid4().hex + '.pending')
    pending.write_text(json.dumps(receipt, indent=2))
    removed = remove_group(group_id)
    pending.rename(pending.with_suffix('.json'))
    return removed


def stopped_shows():
    """Live shows whose server is not answering."""
    return [m for m in all_shows() if live_target(m) and not target_up(live_target(m))]


def clear_stopped():
    return [m["id"] for m in stopped_shows() if remove_show(m["id"])]


@serialized
def clear_all():
    """Explicit human removal of the entire library, including kept previews."""
    shows = all_shows()
    recipes = {m['runtime']['id']:m['runtime'] for m in shows if m.get('runtime')}
    # Stop first so a failed job stop leaves every entry available for retry.
    for recipe in recipes.values():
        runtime.cleanup(STATE, recipe)
    return [m['id'] for m in shows if remove_show(m['id'])]


def sweep(now=None):
    """Offline entries remain in the library until explicitly removed."""
    return []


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
    """Retention is explicit; historical work is never silently deleted."""
    return None


@serialized
def create_show(target, title=None, entry=None, key=None, manifest=None, publisher=None, cwd=None):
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
    root = None if is_url else (source if source.is_dir() else source.parent)
    actual_entry = '' if is_url else (pick_entry(root, entry) if source.is_dir() else source.name)
    manifest_path = Path(manifest).expanduser().resolve() if manifest else (root / 'stage.json' if root else None)
    if manifest and not manifest_path.is_file():
        raise SystemExit('agent-show: manifest file does not exist')
    specification, views = registry.read_manifest(manifest_path, root, actual_entry)
    try:
        lifecycle, recipe = runtime.validate(specification, target, {5173, 8774, PORT, *LIVE_PORTS})
    except (ValueError, TypeError, OSError) as error:
        raise SystemExit('agent-show: invalid lifecycle or runtime: ' + str(error))
    name = title or specification.get('title') or name
    key = key or specification.get('key')
    show_id = f"{stamp}-{slugify(name)}"
    show_dir = SHOWS / show_id
    suffix = 1
    while show_dir.exists():
        suffix += 1
        show_id = f"{stamp}-{slugify(name)}-{suffix}"
        show_dir = SHOWS / show_id
    SHOWS.mkdir(parents=True, exist_ok=True)
    pending = SHOWS / ('.pending-' + uuid.uuid4().hex)
    files_dir = pending / 'files'
    pending.mkdir()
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
        published_ns=time.time_ns(),
        cwd=os.getcwd() if cwd is None else cwd,
        project=project_name(os.getcwd() if cwd is None else cwd),
    )
    if root:
        context = checkout_context(root)
        if context:
            meta['worktree'] = context
    meta['views'] = views
    if publisher:
        meta['publisher'] = {'label': publisher}
    registry.enrich(meta, STATE, key)
    if lifecycle is not None:
        meta['lifecycle'] = lifecycle
    if recipe is not None:
        meta['runtime'] = runtime.identify(STATE, meta['group'], recipe)
    (pending / 'meta.json').write_text(json.dumps(meta, indent=2))
    pending.rename(show_dir)
    if live_target(meta):
        port = give_port(show_id)
        if port:
            meta["port"] = port
    return meta


@serialized
def add_link(target):
    """Register a browser-supplied URL, never a local file or process recipe."""
    if not isinstance(target, str) or not target.strip() or len(target) > 4096:
        raise ValueError('Enter an http:// or https:// app URL.')
    target = target.strip()
    if re.search(r'[\s\\\x00-\x1f\x7f]', target):
        raise ValueError('Use a URL without spaces or control characters.')
    url = urllib.parse.urlsplit(target)
    if url.scheme not in ('http', 'https') or not url.hostname or url.port == 0:
        raise ValueError('Enter an http:// or https:// app URL.')
    if url.username is not None or url.password is not None:
        raise ValueError('Use a URL without a username or password.')
    stage_name = urllib.parse.urlsplit('//' + (tailnet_netloc(PORT) or '')).hostname
    if url.hostname in (*LOOPBACK, stage_name) and url.port in (PORT, *LIVE_PORTS):
        raise ValueError('Paste the app server URL, rather than a Stage URL.')
    target = urllib.parse.urlunsplit((url.scheme, url.netloc, url.path or '/', url.query, url.fragment))
    for meta in all_shows():
        saved = urllib.parse.urlsplit(meta.get('url', ''))
        if urllib.parse.urlunsplit((saved.scheme, saved.netloc, saved.path or '/', saved.query, saved.fragment)) == target:
            return {'id': meta['id'], 'existing': True}
    local = live_target({'kind': 'link', 'url': target})
    if local and not target_up(local):
        raise ValueError('That server is not running. Start it, then try again.')
    meta = create_show(target, publisher='Added in Stage', cwd='')
    meta['lifecycle'] = {'purpose': 'App link added in Stage', 'retire_after': 'manual', 'retain': False}
    write_meta(meta)
    return {'id': meta['id'], 'existing': False}


def server_up():
    try:
        with urllib.request.urlopen(f"{local_origin()}/api/shows", timeout=1) as response:
            return response.status == 200
    except OSError:
        return False


def stage_tab_open():
    """True/False for an inspected browser; None when its state is unknown."""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{BROWSER_PORT}/json/list", timeout=1) as response:
            tabs = json.load(response)
    except (OSError, ValueError):
        return None
    if not isinstance(tabs, list):
        return None
    remote = tailnet_origin()
    remote_url = urllib.parse.urlsplit(remote) if remote else None
    unknown = False
    for tab in tabs:
        if not isinstance(tab, dict) or not isinstance(tab.get("type"), str):
            unknown = True
            continue
        if tab["type"] != "page":
            continue
        if not isinstance(tab.get("url"), str) or not tab["url"]:
            unknown = True
            continue
        try:
            url = urllib.parse.urlsplit(tab["url"])
            local = url.scheme == "http" and url.hostname in LOOPBACK and url.port == PORT
            tailnet = remote_url is not None and (
                url.scheme, url.hostname, url.port or 443
            ) == (remote_url.scheme, remote_url.hostname, remote_url.port or 443)
        except ValueError:
            unknown = True
            continue
        # Only the Stage shell counts; a copied page or API response doesn't.
        if (local or tailnet) and url.path in ("", "/"):
            return True
    return None if unknown else False


@serialized
def ensure_stage_tab():
    """Serialize inspection + creation across simultaneous agent-show calls."""
    present = stage_tab_open()
    if present is None:
        print("agent-show: work registered; could not verify browser tabs, "
              "so the browser was left unchanged.", file=sys.stderr)
        return 0
    if present:
        return 0
    opened = subprocess.run([str(HERE / "agent-open"), f"{local_origin()}/"],
                            capture_output=True, text=True)
    if opened.returncode != 0:
        print(f"agent-show: agent-open failed: {opened.stderr.strip()}", file=sys.stderr)
        return 1
    return 0


def tailnet_origin(port=None, *, strict=False):
    """The https origin other devices use for PORT (default: the stage's),
    when `tailscale serve` has one."""
    tailscale = shutil.which("tailscale") or "/usr/local/bin/tailscale"
    try:
        out = subprocess.run(
            [tailscale, "serve", "status", "--json"],
            capture_output=True, text=True, timeout=3, check=True,
        ).stdout
        config = json.loads(out or "{}")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        if strict:
            raise RuntimeError('Cannot verify Tailscale Stage addresses; no browser tab was opened.') from error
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
    meta = create_show(args.target, args.title, args.entry, args.key, args.manifest,
                       publisher=publisher_label(getattr(args, "agent_label", None)))
    up = server_up()
    print(f"Shown: {meta['identity']['name']} — {meta['title']}")
    print(f"{local_origin()}/#show={meta['id']}")
    for view in meta['views']:
        print(f"  {view['identity']['name']} — {view['title']}")
        print(f"  {local_origin()}/#show={meta['id']}&view={urllib.parse.quote(view['id'])}")
    print(f"{local_origin()}/")
    remote = tailnet_origin()
    port = meta.get("port")
    if remote and (meta["kind"] == "files" or (port and tailnet_origin(port))):
        print(f"{remote}/#show={meta['id']}")
        for view in meta['views']:
            print(f"  {view['identity']['name']}: {remote}/#show={meta['id']}&view={urllib.parse.quote(view['id'])}")
    if port:
        ownership = 'managed preview; start it with the Stage play control' if meta.get('runtime') else 'keep that server running'
        print(f"(live on port {port}, from {meta['url']}; {ownership})")
        if remote and not tailnet_origin(port):
            print(f"(not on the phone until: tailscale serve --bg --https={port} http://127.0.0.1:{port})")
    elif meta["kind"] == "link":
        print(f"(a link, not embedded: {meta['url']})")
    if not up:
        print("agent-show: the stage server is not running; start it with "
              "`launchctl kickstart gui/$(id -u)/com.marx.agent-stage`", file=sys.stderr)
        return 1
    return 0 if args.no_open else ensure_stage_tab()


def cmd_list(_args):
    if getattr(_args, 'json', False):
        print(json.dumps(all_shows(), indent=2))
        return 0
    for meta in all_shows():
        print(f"{meta['identity']['name']}  {meta['created']}  {meta['id']}  {meta['title']}  {show_path(meta)}")
        for view in meta['views']:
            print(f"  {view['identity']['name']}  {view['title']}")
    return 0


def cmd_runtime(args):
    try:
        print(json.dumps({'runtime_status':runtime_action(args.id, args.action)}))
        return 0
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        print(str(error), file=sys.stderr)
        return 1


def cmd_retire(args):
    try:
        print(json.dumps({'removed':retire_group(args.group, args.event, args.evidence)}))
        return 0
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        print(str(error), file=sys.stderr)
        return 1


def cmd_clear(args):
    if args.all:
        gone = clear_all()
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


STAGE_PAGE = (HERE / "agent-stage.html").read_text()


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
        removes every live show whose server has stopped. DELETE /api/groups/<id>
        removes every revision of that show."""
        if self.stranger():
            return None
        url = urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(url.path)
        one = re.fullmatch(r"/api/shows/([^/]+)", path)
        group = re.fullmatch(r"/api/groups/([^/]+)", path)
        try:
            if group:
                removed = remove_group(group.group(1))
            elif one:
                removed = [one.group(1)] if remove_show(one.group(1)) else []
            elif path == "/api/shows" and urllib.parse.parse_qs(url.query).get("stopped") == ["1"]:
                removed = clear_stopped()
            elif path == "/api/shows" and urllib.parse.parse_qs(url.query).get("all") == ["1"]:
                removed = clear_all()
            else:
                return self.send_body(b"Not found", "text/plain", HTTPStatus.NOT_FOUND)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return self.send_body(json.dumps({"error": "Could not remove saved files. Try again."}).encode(),
                                  "application/json", HTTPStatus.INTERNAL_SERVER_ERROR)
        status = HTTPStatus.OK if removed or not (one or group) else HTTPStatus.NOT_FOUND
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
            checkouts = {}
            runtimes = {}
            for meta in shows:
                recipe = meta.pop('runtime', None)
                if recipe:
                    if recipe['id'] not in runtimes:
                        runtimes[recipe['id']] = runtime.status(STATE, recipe)
                    meta['runtime_status'] = runtimes[recipe['id']]
                    meta['runtime_id'] = recipe['id']
                if live_target(meta):
                    meta["live"] = True
                    target_port = live_target(meta)[1]
                    up = target_up(live_target(meta))
                    if up and target_port not in checkouts:
                        checkouts[target_port] = server_checkout(target_port)
                    meta["server_worktree"] = checkouts.get(target_port) if up else None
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
        if urllib.parse.urlparse(self.path).path == '/api/shows':
            try:
                if self.headers.get_content_type() != 'application/json':
                    raise ValueError('Send the app URL as JSON.')
                length = int(self.headers.get('Content-Length', '0'))
                if not 0 < length <= 8192:
                    raise ValueError('The URL request is empty or too large.')
                body = json.loads(self.rfile.read(length))
                if not isinstance(body, dict) or set(body) != {'url'}:
                    raise ValueError('Provide only the app URL.')
                result = add_link(body['url'])
                status = HTTPStatus.OK if result['existing'] else HTTPStatus.CREATED
            except (ValueError, UnicodeError) as error:
                result, status = {'error': str(error)}, HTTPStatus.BAD_REQUEST
            except OSError:
                result, status = {'error': 'Could not save this show. Try again.'}, HTTPStatus.INTERNAL_SERVER_ERROR
            return self.send_body(json.dumps(result).encode(), 'application/json', status)
        route = re.fullmatch(r"/api/runtime/([^/]+)/(start|restart|stop)", urllib.parse.unquote(urllib.parse.urlparse(self.path).path))
        if route:
            try:
                result = {'runtime_status':runtime_action(*route.groups())}
                status = HTTPStatus.OK
            except (ValueError, OSError, subprocess.TimeoutExpired) as error:
                result, status = {'error':str(error)}, HTTPStatus.CONFLICT
            return self.send_body(json.dumps(result).encode(), 'application/json', status)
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
    # Offline shows stay registered; proxy ports are reclaimed on demand.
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
    show.add_argument("--key", help="stable show key within this project")
    show.add_argument("--manifest", help="stage.json with named views (auto-detected beside copied entry)")
    show.add_argument("--agent-label", help="publishing conversation or pane label (auto-detected in agent-shell)")
    show.add_argument("--no-open", action="store_true", help="do not open the stage in the agent browser")
    show.set_defaults(func=cmd_show)
    sub.add_parser("serve", help="run the stage server").set_defaults(func=cmd_serve)
    listing = sub.add_parser("list", help="list shows, newest first")
    listing.add_argument('--json', action='store_true', help='include local recipes and lifecycle metadata')
    listing.set_defaults(func=cmd_list)
    control = sub.add_parser('runtime', help='control an explicitly owned preview server')
    control.add_argument('id')
    control.add_argument('action', choices=['start','restart','stop'])
    control.set_defaults(func=cmd_runtime)
    retire = sub.add_parser('retire', help='retire a group after a verified milestone')
    retire.add_argument('group')
    retire.add_argument('--event', required=True, choices=['dev','production','superseded'])
    retire.add_argument('--evidence', required=True)
    retire.set_defaults(func=cmd_retire)
    clear = sub.add_parser("clear", help="remove shows (default: live shows whose server has stopped)")
    clear.add_argument("ids", nargs="*", help="show ids from `list`")
    clear.add_argument("--all", action="store_true", help="remove every show")
    clear.set_defaults(func=cmd_clear)
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
