"""Stage behaviour, against a temp state directory and a server on a free port.

No existing test covers the stage; the nearest, agent-workspace.test.py,
covers where the agent browser's windows go, not what is served.
Nothing here opens a browser or touches the real stage.
"""
import importlib.util
import json
from pathlib import Path
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "agent-stage.py"
HIDDEN = "." + "env"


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


if __name__ == "__main__":
    unittest.main()
