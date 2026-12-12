"""Stage behaviour, against a temp state directory and a server on a free port.

No existing test covers the stage; the nearest, agent-workspace.test.py,
covers where the agent browser's windows go, not what is served.
Nothing here opens a browser or touches the real stage.
"""
import importlib.util
import json
from pathlib import Path
import socket
import socketserver
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "agent-stage.py"
HIDDEN = "." + "env"


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


class Echo(BaseHTTPRequestHandler):
    """A stand-in dev server: answers with what it was asked."""
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        body = json.dumps({"path": self.path, **{k.lower(): v for k, v in self.headers.items()}}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def stamp(value):
    """A `time.strftime' stand-in that fixes the show id's timestamp."""
    return lambda fmt: value if "%H%M%S" in fmt else "t"


class StageTest(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("stage", SCRIPT)
        self.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.m)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.m.STATE = self.root / "state"
        self.m.SHOWS = self.m.STATE / "shows"
        self.work = self.root / "work"
        self.work.mkdir()

    def serve(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), self.m.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return f"http://127.0.0.1:{server.server_address[1]}"

    def upstream(self):
        """A running stand-in dev server; returns it and its address."""
        server = ThreadingHTTPServer(("127.0.0.1", 0), Echo)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server, f"127.0.0.1:{server.server_address[1]}"

    def live(self, count=1):
        """COUNT live proxies on free ports, set as the whole pool."""
        ports = []
        for _ in range(count):
            server = self.m.LiveServer(("127.0.0.1", 0), self.m.LiveProxy)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
            ports.append(server.server_address[1])
        self.m.LIVE_PORTS = ports
        return ports

    def get(self, url):
        with urllib.request.urlopen(url, timeout=3) as response:
            return response.status, response.read().decode()

    def assert_404(self, url):
        with self.assertRaises(urllib.error.HTTPError) as caught:
            self.get(url)
        self.assertEqual(caught.exception.code, 404, url)

    def test_folder_is_copied_and_served_without_hidden_files(self):
        site = self.work / "study"
        (site / "posters").mkdir(parents=True)
        (site / "index.html").write_text("<h1>board</h1>")
        (site / "posters" / "a.txt").write_text("poster")
        (site / HIDDEN).write_text("TOKEN=x")
        (site / "node_modules").mkdir()
        (site / "node_modules" / "big.js").write_text("x")
        meta = self.m.create_show(str(site))
        self.assertEqual(meta["entry"], "index.html")
        self.assertEqual(meta["title"], "study")
        origin = self.serve()
        self.assertEqual(self.get(f"{origin}/s/{meta['id']}/")[1], "<h1>board</h1>")
        self.assertEqual(self.get(f"{origin}/s/{meta['id']}/posters/a.txt")[1], "poster")
        self.assert_404(f"{origin}/s/{meta['id']}/{HIDDEN}")
        self.assert_404(f"{origin}/s/{meta['id']}/node_modules/big.js")

    def test_html_file_brings_its_folder_and_other_files_come_alone(self):
        (self.work / "page.html").write_text("<link href=style.css>")
        (self.work / "style.css").write_text("body{}")
        (self.work / "shot.png").write_bytes(b"\x89PNG")
        page = self.m.create_show(str(self.work / "page.html"))
        shot = self.m.create_show(str(self.work / "shot.png"))
        self.assertEqual(page["entry"], "page.html")
        self.assertTrue((self.m.SHOWS / page["id"] / "files" / "style.css").is_file())
        self.assertEqual(
            [p.name for p in (self.m.SHOWS / shot["id"] / "files").iterdir()], ["shot.png"])

    def test_requests_cannot_leave_the_show(self):
        (self.work / "index.html").write_text("ok")
        meta = self.m.create_show(str(self.work))
        (self.m.STATE / "outside.txt").write_text("no")
        origin = self.serve()
        for path in ("../../outside.txt", "..%2f..%2foutside.txt", "%2e%2e/meta.json"):
            self.assert_404(f"{origin}/s/{meta['id']}/{path}")

    def test_newest_show_is_first_and_a_url_is_kept_as_a_link(self):
        (self.work / "index.html").write_text("one")
        with patch.object(self.m.time, "strftime", side_effect=stamp("20261209-100000")):
            first = self.m.create_show(str(self.work), title="First")
        with patch.object(self.m.time, "strftime", side_effect=stamp("20261209-100001")):
            second = self.m.create_show("http://127.0.0.1:5181/movies", title="Live")
        origin = self.serve()
        shows = json.loads(self.get(f"{origin}/api/shows")[1])
        self.assertEqual([s["id"] for s in shows], [second["id"], first["id"]])
        self.assertEqual(shows[0]["kind"], "link")
        self.assertEqual(self.m.show_path(shows[0]), "http://127.0.0.1:5181/movies")
        # A local URL takes a port from the live pool; an outside page does not.
        self.assertEqual(shows[0]["port"], self.m.LIVE_PORTS[0])
        self.assertTrue(shows[0]["live"])
        outside = self.m.create_show("https://example.com/page", title="Outside")
        self.assertNotIn("port", outside)
        self.assertNotIn("live", json.loads(self.get(f"{origin}/api/shows")[1])[0])
        self.assertEqual(self.m.show_path(shows[1]), f"/s/{first['id']}/index.html")

    def test_old_shows_are_pruned(self):
        (self.work / "index.html").write_text("x")
        self.m.KEEP = 2
        ids = []
        for n in range(4):
            with patch.object(self.m.time, "strftime", side_effect=stamp(f"20261209-10000{n}")):
                ids.append(self.m.create_show(str(self.work))["id"])
        self.assertEqual([s["id"] for s in self.m.all_shows()], [ids[3], ids[2]])

    def test_oversized_and_missing_targets_are_refused(self):
        (self.work / "big.bin").write_bytes(b"x" * 2048)
        self.m.MAX_BYTES = 1024
        with self.assertRaises(SystemExit):
            self.m.create_show(str(self.work / "big.bin"))
        with self.assertRaises(SystemExit):
            self.m.create_show(str(self.work / "nope.html"))
        self.assertEqual(self.m.all_shows(), [])

    def test_stage_tab_detection_ignores_a_show_opened_on_its_own(self):
        stage = f"http://127.0.0.1:{self.m.PORT}/"

        class Tabs:
            def __init__(self, tabs):
                self.tabs = tabs

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def read(self):
                return json.dumps(self.tabs).encode()

        for tabs, expected in (
            ([{"type": "page", "url": stage}], True),
            ([{"type": "page", "url": stage + "s/abc/index.html"}], False),
            ([{"type": "page", "url": "https://example.com/"}], False),
        ):
            with patch.object(self.m.urllib.request, "urlopen", return_value=Tabs(tabs)):
                self.assertEqual(self.m.stage_tab_open(), expected, tabs)


    # Closest existing case: test_stage_tab_detection_ignores_a_show_opened_on_its_own.
    # That one only reads the tab list; this one closes tabs, and its distinct
    # failure is taking the window down by closing the last tab.
    def test_blank_tabs_are_closed_but_never_the_last_tab(self):
        blank = {"type": "page", "id": "B1", "url": "about:blank"}
        stage = {"type": "page", "id": "S1", "url": f"http://127.0.0.1:{self.m.PORT}/"}
        for tabs, expected in (([blank, stage], ["B1"]), ([blank], []), ([stage], [])):
            closed = []

            class Reply:
                def __init__(self, body): self.body = body
                def __enter__(self): return self
                def __exit__(self, *a): return False
                def read(self): return self.body
                def close(self): pass

            def urlopen(url, timeout=None, tabs=tabs, closed=closed):
                if "/json/close/" in url:
                    closed.append(url.rsplit("/", 1)[1])
                    return Reply(b"")
                return Reply(json.dumps(tabs).encode())

            with patch.object(self.m.urllib.request, "urlopen", side_effect=urlopen):
                self.m.close_blank_tabs()
            self.assertEqual(closed, expected, tabs)

    # No existing case covers the home-screen install.
    def test_stage_installs_as_a_full_screen_app(self):
        origin = self.serve()
        page = self.get(f"{origin}/")[1]
        self.assertIn('rel="manifest"', page)
        self.assertIn("apple-mobile-web-app-capable", page)
        manifest = json.loads(self.get(f"{origin}/manifest.webmanifest")[1])
        self.assertEqual(manifest["display"], "standalone")
        for size in (180, 192, 512):
            with urllib.request.urlopen(f"{origin}/icon-{size}.png", timeout=3) as response:
                data = response.read()
            self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(int.from_bytes(data[16:20], "big"), size)
        with self.assertRaises(urllib.error.HTTPError):
            self.get(f"{origin}/icon-99999.png")


    # Closest existing case: test_folder_is_copied_and_served_without_hidden_files,
    # which asserts what a show serves.  This is who showed it, and its own
    # failure mode is a worktree or subfolder naming the wrong project.
    def test_a_show_records_the_project_it_came_from(self):
        repo = self.root / ".dotfiles"
        (repo / ".git").mkdir(parents=True)
        (repo / "macos" / "scripts").mkdir(parents=True)
        worktree = self.root / "worktrees" / "casa" / "topic"
        worktree.mkdir(parents=True)
        (worktree / ".git").write_text(f"gitdir: {self.root}/casa/.git/worktrees/topic\n")
        plain = self.root / "agent-workshop"
        plain.mkdir()
        for directory, expected in ((repo / "macos" / "scripts", "dotfiles"),
                                    (worktree, "casa"), (plain, "agent-workshop"),
                                    (Path.home(), ""), ("", "")):
            self.assertEqual(self.m.project_name(str(directory)), expected, directory)
        (self.work / "index.html").write_text("x")
        with patch.object(self.m.os, "getcwd", return_value=str(repo / "macos")):
            meta = self.m.create_show(str(self.work))
        self.assertEqual(meta["project"], "dotfiles")
        # A show made before projects were recorded is named from its cwd.
        legacy = dict(meta, cwd=str(plain))
        del legacy["project"]
        (self.m.SHOWS / meta["id"] / "meta.json").write_text(json.dumps(legacy))
        self.assertEqual(self.m.all_shows()[0]["project"], "agent-workshop")

    # Closest existing case: test_newest_show_is_first_and_a_url_is_kept_as_a_link,
    # which asserts what is stored for a URL.  This is the forwarding itself:
    # its failures are a dev server refusing the stage's Host or Origin, and a
    # stopped or missing server leaving a blank frame.
    def test_a_local_url_is_served_through_its_own_port(self):
        port, spare = self.live(2)
        server, netloc = self.upstream()
        meta = self.m.create_show(f"http://{netloc}/app#request/recommend", title="Live")
        self.assertEqual(meta["port"], port)
        request = urllib.request.Request(
            f"http://127.0.0.1:{port}/movies?x=1",
            headers={"Origin": f"http://127.0.0.1:{port}", "Referer": f"http://127.0.0.1:{port}/page"})
        with urllib.request.urlopen(request, timeout=3) as response:
            seen = json.loads(response.read())
        self.assertEqual(seen["path"], "/movies?x=1")
        self.assertEqual(seen["host"], netloc)
        self.assertEqual(seen["origin"], f"http://{netloc}")
        self.assertEqual(seen["referer"], f"http://{netloc}/page")
        self.assertEqual(seen["connection"], "close")
        with self.assertRaises(urllib.error.HTTPError) as unused:
            self.get(f"http://127.0.0.1:{spare}/")
        self.assertEqual(unused.exception.code, 404)
        server.shutdown()
        server.server_close()
        with self.assertRaises(urllib.error.HTTPError) as stopped:
            self.get(f"http://127.0.0.1:{port}/")
        self.assertEqual(stopped.exception.code, 502)
        page = stopped.exception.read().decode()
        self.assertIn("stopped", page)
        self.assertIn(netloc, page)

    # Closest existing case: test_a_local_url_is_served_through_its_own_port.
    # An upgraded connection is not one request and one reply: it must keep its
    # Connection header and stay open both ways, which is what hot reload needs.
    def test_an_upgraded_connection_stays_open_both_ways(self):
        heads = []

        class Upgrading(socketserver.BaseRequestHandler):
            def handle(self):
                data = b""
                while b"\r\n\r\n" not in data:
                    data += self.request.recv(4096)
                heads.append(data.decode())
                self.request.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")
                self.request.sendall(self.request.recv(4096).upper())

        server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Upgrading)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        netloc = f"127.0.0.1:{server.server_address[1]}"
        (port,) = self.live()
        self.m.create_show(f"http://{netloc}/")
        with socket.create_connection(("127.0.0.1", port), timeout=3) as client:
            client.sendall(f"GET /ws HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n".encode())
            reply = b""
            while b"\r\n\r\n" not in reply:
                reply += client.recv(4096)
            self.assertTrue(reply.startswith(b"HTTP/1.1 101"))
            client.sendall(b"ping")
            self.assertEqual(client.recv(4096), b"PING")
        self.assertIn(f"Host: {netloc}", heads[0])
        self.assertIn("Connection: Upgrade", heads[0])
        self.assertNotIn("Connection: close", heads[0])

    # Closest existing case: test_old_shows_are_pruned, which bounds how many
    # shows are kept.  The pool is a second, smaller limit with its own order:
    # a stopped server gives up its port before a running one, however old.
    def test_a_full_pool_takes_a_port_from_a_stopped_show_then_the_oldest(self):
        self.m.LIVE_PORTS = [free_port(), free_port()]
        _, running = self.upstream()
        stopped = f"127.0.0.1:{free_port()}"
        made = {}
        for n, (name, netloc) in enumerate((("a", running), ("b", stopped), ("c", running), ("d", running))):
            with patch.object(self.m.time, "strftime", side_effect=stamp(f"20261209-10000{n}")):
                made[name] = self.m.create_show(f"http://{netloc}/", title=name)["id"]
            if name == "c":
                ports = {m["title"]: m.get("port") for m in self.m.all_shows()}
                self.assertEqual(ports, {"a": self.m.LIVE_PORTS[0], "b": None, "c": self.m.LIVE_PORTS[1]})
        ports = {m["title"]: m.get("port") for m in self.m.all_shows()}
        self.assertEqual(ports, {"a": None, "b": None, "c": self.m.LIVE_PORTS[1], "d": self.m.LIVE_PORTS[0]})
        origin = self.serve()
        shows = {s["title"]: s for s in json.loads(self.get(f"{origin}/api/shows")[1])}
        self.assertTrue(shows["d"]["up"])
        self.assertTrue(shows["a"]["live"])
        self.assertNotIn("up", shows["a"])
        # Going back to a show that lost its port gives it one again.
        claim = urllib.request.Request(f"{origin}/api/live/{made['a']}", data=b"", method="POST")
        with urllib.request.urlopen(claim, timeout=3) as response:
            self.assertEqual(json.loads(response.read())["port"], self.m.LIVE_PORTS[1])
        ports = {m["title"]: m.get("port") for m in self.m.all_shows()}
        self.assertEqual(ports, {"a": self.m.LIVE_PORTS[1], "b": None, "c": None, "d": self.m.LIVE_PORTS[0]})
        with self.assertRaises(urllib.error.HTTPError) as refused:
            urllib.request.urlopen(urllib.request.Request(f"{origin}/api/live/nope", data=b"", method="POST"), timeout=3)
        self.assertEqual(refused.exception.code, 409)


    def delete(self, url, **headers):
        request = urllib.request.Request(url, method="DELETE", headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=3) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as error:
            return error.code, None

    def three_shows(self):
        """A copied show, a live show that runs and one that has stopped."""
        self.m.LIVE_PORTS = [free_port(), free_port()]
        (self.work / "index.html").write_text("x")
        _, running = self.upstream()
        made = {}
        for n, (name, target) in enumerate((("files", str(self.work)), ("running", f"http://{running}/"),
                                            ("stopped", f"http://127.0.0.1:{free_port()}/"))):
            with patch.object(self.m.time, "strftime", side_effect=stamp(f"20261209-10000{n}")):
                made[name] = self.m.create_show(target, title=name)["id"]
        return made

    def titles(self):
        return sorted(m["title"] for m in self.m.all_shows())

    # Closest existing case: test_old_shows_are_pruned, which is the stage
    # dropping the oldest shows by count.  This is a person removing a chosen
    # show, whose own failures are a crafted id reaching outside the shows
    # folder and "clear stopped" taking a show that still runs.
    def test_a_show_can_be_removed_and_stopped_ones_cleared(self):
        made = self.three_shows()
        origin = self.serve()
        listed = {s["title"]: s for s in json.loads(self.get(f"{origin}/api/shows")[1])}
        self.assertEqual({t: s.get("stopped") for t, s in listed.items()},
                         {"files": None, "running": False, "stopped": True})
        for bad in ("nope", "%2e%2e", "%2e%2e%2f%2e%2e", ""):
            self.assertEqual(self.delete(f"{origin}/api/shows/{bad}")[0], 404, bad)
        self.assertEqual(self.delete(f"{origin}/api/shows")[0], 404)
        self.assertEqual(self.titles(), ["files", "running", "stopped"])
        self.assertEqual(self.delete(f"{origin}/api/shows?stopped=1"), (200, {"removed": [made["stopped"]]}))
        self.assertEqual(self.titles(), ["files", "running"])
        self.assertEqual(self.delete(f"{origin}/api/shows?stopped=1"), (200, {"removed": []}))
        self.assertEqual(self.delete(f"{origin}/api/shows/{made['files']}"), (200, {"removed": [made["files"]]}))
        self.assertEqual(self.titles(), ["running"])
        self.assertFalse((self.m.SHOWS / made["files"]).exists())
        # The command line does the same.
        self.assertEqual(self.m.main(["clear", "nope"]), 1)
        self.assertEqual(self.m.main(["clear", "--all"]), 0)
        self.assertEqual(self.titles(), [])

    # Closest existing case: test_a_full_pool_takes_a_port_from_a_stopped_show_then_the_oldest,
    # where a stopped show loses its port.  Here it loses its place on the
    # stage, on a timer, and the distinct failure is removing a server that
    # was only restarting.
    def test_a_stopped_live_show_is_removed_after_the_wait(self):
        made = self.three_shows()
        self.m.STOPPED_MINUTES = 30
        self.assertEqual(self.m.sweep(now=1000), [])
        self.assertEqual(self.m.sweep(now=1000 + 29 * 60), [])
        self.assertEqual(self.titles(), ["files", "running", "stopped"])
        # It comes back: the wait starts over the next time it stops.
        with patch.object(self.m, "target_up", return_value=True):
            self.assertEqual(self.m.sweep(now=1000 + 29 * 60), [])
        self.assertEqual(self.m.sweep(now=5000), [])
        self.assertEqual(self.m.sweep(now=5000 + 29 * 60), [])
        self.assertEqual(self.m.sweep(now=5000 + 30 * 60), [made["stopped"]])
        self.assertEqual(self.titles(), ["files", "running"])

    # Closest existing case: test_a_local_url_is_served_through_its_own_port,
    # which proves the proxy hands the dev server the Host and Origin it
    # trusts.  That rewriting is why this exists: a page on another site, or
    # a DNS name pointed at 127.0.0.1, must be turned away before it.
    def test_requests_under_an_unknown_host_or_origin_are_refused(self):
        (port,) = self.live()
        _, netloc = self.upstream()
        self.m.create_show(f"http://{netloc}/", title="Live")
        origin = self.serve()
        stage_port = int(origin.rsplit(":", 1)[1])

        def status(url, **headers):
            try:
                with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=3) as response:
                    return response.status
            except urllib.error.HTTPError as error:
                return error.code

        tailnet = {stage_port: "https://box.example.ts.net:8795", port: "https://box.example.ts.net:8830"}
        with patch.object(self.m, "tailnet_origin", side_effect=lambda p=None: tailnet.get(p)):
            for base, own, name in ((origin, f"127.0.0.1:{stage_port}", "box.example.ts.net:8795"),
                                    (f"http://127.0.0.1:{port}", f"127.0.0.1:{port}", "box.example.ts.net:8830")):
                page = f"{base}/api/shows" if base == origin else f"{base}/"
                self.assertEqual(status(page), 200, base)
                self.assertEqual(status(page, Host=name, Origin=f"https://{name}"), 200, name)
                self.assertEqual(status(page, Origin=f"http://{own}"), 200, own)
                self.assertEqual(status(page, Host="evil.example"), 403, base)
                self.assertEqual(status(page, Host=f"evil.example:{own.rsplit(':', 1)[1]}"), 403, base)
                self.assertEqual(status(page, Origin="https://evil.example"), 403, base)
                self.assertEqual(status(page, Origin="null"), 403, base)
            # The live port does not take the stage's own tailnet name, or the other way round.
            self.assertEqual(status(f"http://127.0.0.1:{port}/", Host="box.example.ts.net:8795"), 403)
            self.assertEqual(self.delete(f"{origin}/api/shows?stopped=1", Origin="https://evil.example")[0], 403)
            claim = urllib.request.Request(f"{origin}/api/live/x", data=b"", method="POST",
                                           headers={"Origin": "https://evil.example"})
            with self.assertRaises(urllib.error.HTTPError) as refused:
                urllib.request.urlopen(claim, timeout=3)
            self.assertEqual(refused.exception.code, 403)


    # Closest existing case: test_stage_installs_as_a_full_screen_app, which
    # asserts what the page carries for a phone.  This is how an open page
    # learns it is out of date; its failure is a phone running old code for
    # days, or reloading forever because the two versions never agree.
    def test_the_page_and_the_server_name_the_same_build(self):
        origin = self.serve()
        with urllib.request.urlopen(f"{origin}/", timeout=3) as response:
            page, served = response.read().decode(), response.headers["X-Stage-Version"]
        with urllib.request.urlopen(f"{origin}/api/shows", timeout=3) as response:
            polled = response.headers["X-Stage-Version"]
        self.assertRegex(served, r"^[0-9a-f]{12}$")
        self.assertEqual(served, polled)
        self.assertIn(f"const VERSION = '{served}';", page)
        self.assertNotIn("__STAGE_VERSION__", page)


if __name__ == "__main__":
    unittest.main()
