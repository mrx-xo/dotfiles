"""Stage behaviour, against a temp state directory and a server on a free port.

No existing test covers the stage; the nearest, agent-workspace.test.py,
covers where the agent browser's windows go, not what is served.
Nothing here opens a browser or touches the real stage.
"""
import importlib.util
import argparse
import contextlib
import io
import json
from pathlib import Path
import socket
import socketserver
import subprocess
import sys
import time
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

    def git_worktrees(self):
        repo = self.root / "repository"
        repo.mkdir()
        def git(*args):
            return subprocess.check_output(["git", "-C", str(repo), *args], stderr=subprocess.DEVNULL, text=True)
        git("init", "-b", "main")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "init")
        topic = self.root / "topic checkout"
        git("worktree", "add", "-b", "feature/topic", str(topic))
        return repo, topic

    # Closest: publisher metadata API test. A real listener in a different
    # checkout catches attribution to the publisher and stale reused ports.
    def test_live_worktree_follows_server_not_publisher(self):
        repo, topic = self.git_worktrees()
        port = free_port()
        def start(cwd):
            process = subprocess.Popen([sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1"], cwd=cwd,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.addCleanup(lambda: (process.terminate(), process.wait()) if process.poll() is None else None)
            for _ in range(100):
                if self.m.target_up(("127.0.0.1", port)):
                    return process
                time.sleep(.02)
            self.fail("fixture server failed to start")
        process = start(topic)
        meta = self.m.create_show(f"http://127.0.0.1:{port}/")
        origin = self.serve()
        def context():
            return json.loads(self.get(origin + "/api/shows")[1])[0].get("server_worktree")
        self.assertEqual(context(), {"path": str(topic.resolve()), "branch": "feature/topic"})
        process.terminate(); process.wait()
        process = start(repo)
        self.assertEqual(context(), {"path": str(repo.resolve()), "branch": "main"})
        with patch.object(self.m, "target_up", return_value=False):
            self.assertIsNone(context(), "an unreachable source must not claim another interface listener")
        process.terminate(); process.wait()
        self.assertIsNone(context(), "stopped servers must not retain a claimed current checkout")

    # Closest: live ownership above; saved copies need frozen source provenance.
    def test_saved_copy_records_source_worktree(self):
        repo, topic = self.git_worktrees()
        (topic / "index.html").write_text("<p>Preview</p>")
        meta = self.m.create_show(str(topic / "index.html"))
        self.assertEqual(meta.get("worktree"), {"path": str(topic.resolve()), "branch": "feature/topic"})
        subprocess.check_call(["git", "-C", str(topic), "checkout", "-b", "changed"], stderr=subprocess.DEVNULL)
        self.assertEqual(self.m.all_shows()[0]["worktree"]["branch"], "feature/topic")
        self.assertNotIn("worktree", self.m.create_show("https://example.com"))

    # Closest: copied-show serving below. Attribution is captured once for each
    # publication, so a later agent must not overwrite earlier revision authors.
    def test_publisher_is_saved_per_revision_and_reaches_library_api(self):
        (self.work / "index.html").write_text('<section data-stage-section="One"></section><section data-stage-section="Two"></section>')
        first = self.m.create_show(str(self.work), publisher="Film recommendations")
        second = self.m.create_show(str(self.work), publisher="Mobile follow-up")
        legacy = self.m.create_show("https://example.com")
        listed = {m["id"]: m for m in json.loads(self.get(self.serve() + "/api/shows")[1])}
        self.assertEqual(listed[first["id"]]["publisher"], {"label": "Film recommendations"})
        self.assertEqual(listed[second["id"]]["publisher"], {"label": "Mobile follow-up"})
        self.assertEqual(len(listed[first["id"]]["views"]), 2)
        self.assertNotIn("publisher", listed[legacy["id"]])
        self.assertEqual(first["identity"], second["identity"])

    # No existing case resolves the agent-shell caller. The external Emacs
    # boundary is stubbed here; a live read-only lookup verifies PID routing.
    def test_publisher_lookup_is_bounded_and_explicit_label_takes_precedence(self):
        with patch.dict(self.m.os.environ, {}, clear=True), patch.object(self.m.subprocess, "run") as run:
            run.return_value = __import__('subprocess').CompletedProcess([], 0, json.dumps(json.dumps("STAGE UPGRADE")), "")
            self.assertEqual(self.m.publisher_label(), "STAGE UPGRADE")
            self.assertLessEqual(run.call_args.kwargs["timeout"], 3)
            run.reset_mock()
            self.assertEqual(self.m.publisher_label("  Named agent  "), "Named agent")
            run.assert_not_called()
            run.side_effect = self.m.subprocess.TimeoutExpired("emacsclient", 2)
            self.assertIsNone(self.m.publisher_label())
            run.side_effect = None
            run.return_value.stdout = "nil"
            self.assertIsNone(self.m.publisher_label())
        with patch.dict(self.m.os.environ, {"AGENT_STAGE_AGENT_LABEL": "Terminal agent"}):
            self.assertEqual(self.m.publisher_label(), "Terminal agent")
            self.assertEqual(self.m.publisher_label("Explicit agent"), "Explicit agent")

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

    # Closest: test_newest_show_is_first_and_a_url_is_kept_as_a_link.
    # Browser writes need separate HTTP validation and retry coverage.
    def post_link(self, origin, body, **headers):
        request = urllib.request.Request(origin + '/api/shows',
            data=json.dumps(body).encode(), method='POST',
            headers={'Content-Type': 'application/json', **headers})
        try:
            response = urllib.request.urlopen(request, timeout=5)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            return response.status, json.loads(response.read())

    def test_browser_adds_live_link_and_retries_without_another_revision(self):
        (port,) = self.live()
        _, address = self.upstream()
        origin = self.serve()
        url = f'http://{address}/app?screen=one#detail'
        status, result = self.post_link(origin, {'url': '  ' + url + '  '})
        self.assertEqual(status, 201)
        meta, = self.m.all_shows()
        self.assertEqual(meta['id'], result['id'])
        self.assertEqual(meta['url'], url)
        self.assertEqual(meta['port'], port)
        self.assertEqual(meta['cwd'], '')
        self.assertEqual(meta['project'], '')
        self.assertEqual(meta['lifecycle']['retire_after'], 'manual')
        self.assertNotIn('runtime', meta)
        self.assertEqual(self.post_link(origin, {'url': url}),
                         (200, {'id': meta['id'], 'existing': True}))
        self.assertEqual(len(self.m.all_shows()), 1)
        self.assertEqual(self.get(f'http://127.0.0.1:{port}/app')[0], 200)
        status, result = self.post_link(origin, {'url': 'https://example.com'})
        self.assertEqual(status, 201)
        self.assertEqual(self.m.all_shows()[0]['url'], 'https://example.com/')
        self.assertNotIn('port', self.m.all_shows()[0])
        legacy = self.m.create_show('https://legacy.example')
        self.assertEqual(self.post_link(origin, {'url': 'https://legacy.example/'}),
                         (200, {'id': legacy['id'], 'existing': True}))

    def test_browser_add_refuses_invalid_or_unsafe_inputs_without_writing(self):
        origin = self.serve()
        cases = [None, [], {}, {'url': 5}, {'url': str(self.work)},
            {'url': 'file:///tmp/app.html'}, {'url': 'javascript:alert(1)'},
            {'url': 'http://'}, {'url': 'http://localhost:bad'},
            {'url': 'http://localhost:0'}, {'url': 'http://localhost:99999'},
            {'url': 'http://user:pass@localhost:5180'},
            {'url': 'http://example.com/a\nheader'}, {'url': 'http://example.com/a b'},
            {'url': 'https://example.com', 'runtime': {}},
            {'url': 'http://127.0.0.1:' + str(self.m.PORT)},
            {'url': 'http://127.0.0.1:' + str(self.m.LIVE_PORTS[0])},
            {'url': 'http://127.0.0.1:' + str(free_port())},
            {'url': 'https://example.com/' + 'x' * 8200}]
        with patch.object(self.m, 'tailnet_netloc', return_value=None):
            for body in cases:
                with self.subTest(body=str(body)[:80]):
                    status, result = self.post_link(origin, body)
                    self.assertEqual(status, 400)
                    self.assertIn('error', result)
        self.assertEqual(self.m.all_shows(), [])
        request = urllib.request.Request(origin + '/api/shows', data=b'{}',
            headers={'Origin': 'https://evil.example', 'Content-Type': 'application/json'})
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(request, timeout=5)
        self.assertEqual(caught.exception.code, 403)

    def test_old_shows_remain_in_the_library(self):
        (self.work / "index.html").write_text("x")
        self.m.KEEP = 2
        ids = []
        for n in range(4):
            with patch.object(self.m.time, "strftime", side_effect=stamp(f"20261209-10000{n}")):
                ids.append(self.m.create_show(str(self.work))["id"])
        self.assertEqual([s["id"] for s in self.m.all_shows()], list(reversed(ids)))

    def test_manifest_views_and_revisions_keep_their_identity(self):
        (self.work / "index.html").write_text('<section data-stage-section="First">one</section><section data-stage-section="Second">two</section>')
        first = self.m.create_show(str(self.work), title="A study")
        self.assertEqual([v['title'] for v in first['views']], ['First', 'Second'])
        self.assertNotEqual(first['identity']['name'], first['views'][0]['identity']['name'])
        (self.work / "stage.json").write_text(json.dumps({'views': [
            {'id': first['views'][0]['id'], 'title': 'Renamed', 'section': 'First'},
            {'id': 'detail', 'title': 'Details', 'path': 'index.html?mode=detail#here'}]}))
        second = self.m.create_show(str(self.work), title="Updated study")
        self.assertNotEqual(first['id'], second['id'])
        self.assertEqual(first['group'], second['group'])
        self.assertEqual(first['identity'], second['identity'])
        # Keep the discovered id when adopting a manifest; labels may change.
        self.assertEqual(first['views'][0]['identity'], second['views'][0]['identity'])
        again = next(s for s in self.m.all_shows() if s['id'] == second['id'])
        self.assertEqual(second['views'], again['views'])
        self.assertTrue((self.m.SHOWS / first['id'] / 'files/index.html').exists())

    def test_manifest_validation_precedes_publication(self):
        (self.work / 'index.html').write_text('safe')
        for path in ['../outside.html', 'https://example.com/', '//example.com/', '%2e%2e/outside', 'missing.html']:
            with self.subTest(path=path):
                (self.work / 'stage.json').write_text(json.dumps({'views':[{'id':'bad','title':'Bad','path':path}]}))
                with self.assertRaises(SystemExit):
                    self.m.create_show(str(self.work))
                self.assertEqual(self.m.all_shows(), [])

    def test_parallel_registration_and_legacy_migration_are_stable(self):
        from concurrent.futures import ThreadPoolExecutor
        (self.work / 'index.html').write_text('safe')
        with ThreadPoolExecutor(max_workers=6) as pool:
            entries = list(pool.map(lambda n: self.m.create_show(str(self.work), key='study-'+str(n)), range(12)))
        self.assertEqual(len({m['id'] for m in entries}), 12)
        self.assertEqual(len({m['identity']['name'] for m in entries}), 12)
        import subprocess, sys, os
        command = 'import runpy,sys; m=runpy.run_path(sys.argv[1]); m["create_show"](sys.argv[2], key=sys.argv[3])'
        env = dict(os.environ, AGENT_STAGE_DIR=str(self.m.STATE))
        processes = [subprocess.Popen([sys.executable, '-c', command, str(SCRIPT), str(self.work), 'process-'+str(n)], env=env) for n in range(6)]
        for process in processes:
            self.assertEqual(process.wait(timeout=10), 0)
        self.assertEqual(len({m['identity']['name'] for m in self.m.all_shows()}), 18)
        legacy = entries[0].copy()
        legacy.pop('identity'); legacy.pop('views'); legacy.pop('group')
        self.m.write_meta(legacy)
        loaded = self.m.all_shows()
        self.assertEqual(len(loaded), 18)
        self.assertEqual([m['identity'] for m in loaded], [m['identity'] for m in self.m.all_shows()])

    def test_oversized_and_missing_targets_are_refused(self):
        (self.work / "big.bin").write_bytes(b"x" * 2048)
        self.m.MAX_BYTES = 1024
        with self.assertRaises(SystemExit):
            self.m.create_show(str(self.work / "big.bin"))
        with self.assertRaises(SystemExit):
            self.m.create_show(str(self.work / "nope.html"))
        outside = self.root / 'outside.html'
        outside.write_text('outside')
        with self.assertRaises(SystemExit):
            self.m.create_show(str(self.work), entry='../outside.html')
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
            ([{"type": "page", "url": stage + "#show=abc&view=one"}], True),
            ([{"type": "page", "url": f"http://localhost:{self.m.PORT}/#show=abc"}], True),
            ([{"type": "page", "url": f"http://[::1]:{self.m.PORT}"}], True),
            ([{"type": "page", "url": "https://stage.example:8795/#show=abc"}], True),
            ([{"type": "page", "url": stage + "?source=/s/abc"}], True),
            ([{"type": "page", "url": stage + "s/abc/index.html"}], False),
            ([{"type": "page", "url": stage + "api/shows"}], False),
            ([{"type": "page", "url": "http://localhost:9999/"}], False),
            ([{"type": "page", "url": "https://stage.example:8796/"}], False),
            ([{"type": "iframe", "url": stage}], False),
            ([{"type": "page", "url": "https://example.com/"}], False),
        ):
            with self.subTest(tabs=tabs), patch.object(self.m, "tailnet_origin", return_value="https://stage.example:8795"), patch.object(self.m.urllib.request, "urlopen", return_value=Tabs(tabs)):
                self.assertEqual(self.m.stage_tab_open(), expected, tabs)

    # Closest: tab detection above. Exercise publication as well: a failed
    # inspection must still save the work without any browser mutation.
    def test_show_only_opens_when_stage_is_confirmed_absent(self):
        (self.work / 'index.html').write_text('new work')
        for payload, no_open, expected_opens in (
            (b'[]', False, 1),
            (json.dumps([{'type': 'page', 'url': self.m.local_origin() + '/#show=chosen'}, {'type': 'page', 'id': 'blank', 'url': 'about:blank'}]).encode(), False, 0),
            (OSError('browser unavailable'), False, 0),
            (b'not json', False, 0),
            (b'{}', False, 0),
            (b'[null]', False, 0),
            (b'[{"type":"page"}]', False, 0),
            (b'[]', True, 0),
        ):
            with self.subTest(payload=payload, no_open=no_open):
                opened = []
                def browser_read(url, timeout=None):
                    self.assertTrue(url.endswith('/json/list'), url)
                    if isinstance(payload, Exception):
                        raise payload
                    return io.BytesIO(payload)
                real_run = subprocess.run
                def launch(command, **kwargs):
                    if command[0] == "git":
                        return real_run(command, **kwargs)
                    if command[0] == 'emacsclient':
                        return self.m.subprocess.CompletedProcess(command, 0, json.dumps(json.dumps('Test agent')))
                    opened.append(command)
                    return self.m.subprocess.CompletedProcess(command, 0)
                args = argparse.Namespace(target=str(self.work), title=None, entry=None,
                                          key=None, manifest=None, no_open=no_open)
                before = len(self.m.all_shows())
                with patch.object(self.m, 'server_up', return_value=True), patch.object(self.m, 'tailnet_origin', return_value=None), patch.object(self.m.urllib.request, 'urlopen', side_effect=browser_read), patch.object(self.m.subprocess, 'run', side_effect=launch), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(self.m.cmd_show(args), 0)
                self.assertEqual(len(self.m.all_shows()), before + 1)
                self.assertEqual(self.m.all_shows()[0]['publisher']['label'], 'Test agent')
                self.assertEqual(opened, [[str(self.m.HERE / 'agent-open'), self.m.local_origin() + '/']] * expected_opens)


    # Closest: sequential cmd_show coverage above. Concurrent callers expose
    # the separate check-then-open race, even when every inspection succeeds.
    def test_simultaneous_submissions_open_only_one_stage(self):
        from concurrent.futures import ThreadPoolExecutor
        import time
        (self.work / 'index.html').write_text('new work')
        tabs, opened = [], []
        def browser_read(url, timeout=None):
            self.assertTrue(url.endswith('/json/list'), url)
            return io.BytesIO(json.dumps(tabs).encode())
        real_run = subprocess.run
        def launch(command, **kwargs):
            if command[0] == "git":
                return real_run(command, **kwargs)
            if command[0] == 'emacsclient':
                return self.m.subprocess.CompletedProcess(command, 0, json.dumps(json.dumps('Test agent')))
            opened.append(command)
            time.sleep(0.1)  # browser target isn't visible until creation finishes
            tabs.append({'type': 'page', 'url': self.m.local_origin() + '/'})
            return self.m.subprocess.CompletedProcess(command, 0)
        args = argparse.Namespace(target=str(self.work), title=None, entry=None,
                                  key=None, manifest=None, no_open=False)
        with patch.object(self.m, 'server_up', return_value=True), patch.object(self.m, 'tailnet_origin', return_value=None), patch.object(self.m.urllib.request, 'urlopen', side_effect=browser_read), patch.object(self.m.subprocess, 'run', side_effect=launch), contextlib.redirect_stdout(io.StringIO()):
            with ThreadPoolExecutor(max_workers=6) as pool:
                self.assertEqual(list(pool.map(self.m.cmd_show, [args] * 6)), [0] * 6)
        self.assertEqual(len(opened), 1)
        self.assertEqual(len(self.m.all_shows()), 6)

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
        # Explicit clear-all includes live entries and all revisions, regardless
        # of search/filter state. The bare DELETE above remains refused.
        self.m.create_show(str(self.work), title='Another version')
        self.assertEqual(self.delete(f"{origin}/api/shows?all=1", Origin="https://evil.example")[0], 403)
        with patch.object(self.m.shutil, 'rmtree', side_effect=PermissionError('denied')):
            self.assertEqual(self.delete(f"{origin}/api/shows?all=1")[0], 500)
        self.assertEqual(len(self.m.all_shows()), 2)
        status, result = self.delete(f"{origin}/api/shows?all=1")
        self.assertEqual(status, 200)
        self.assertEqual(len(result['removed']), 2)
        self.assertEqual(self.titles(), [])
        self.assertTrue((self.work / 'index.html').exists())
        self.assertEqual(self.delete(f"{origin}/api/shows?all=1"), (200, {'removed':[]}))
        # The command line does the same.
        self.m.create_show('https://example.com', title='CLI check')
        self.assertEqual(self.m.main(["clear", "nope"]), 1)
        self.assertEqual(self.m.main(["clear", "--all"]), 0)
        self.assertEqual(self.titles(), [])

    # Closest case above removes individual revisions; this catches an older
    # revision resurfacing after the whole show was explicitly removed.
    def test_remove_whole_show_includes_all_revisions_and_preserves_other_groups(self):
        (self.work / "index.html").write_text("preview")
        versions = []
        for n in range(3):
            with patch.object(self.m.time, "strftime", side_effect=stamp(f"20261209-11000{n}")):
                versions.append(self.m.create_show(str(self.work), title="Study"))
        with patch.object(self.m.time, "strftime", side_effect=stamp("20261209-110010")):
            other = self.m.create_show("https://example.com", title="Other")
        origin = self.serve()
        group = self.m.all_shows()[-1]["group"]
        self.assertEqual(self.delete(f"{origin}/api/groups/{group}", Origin="https://evil.example")[0], 403)
        self.assertEqual(len(self.m.all_shows()), 4)
        # A request arriving from an older browser may still remove one version.
        self.assertEqual(self.delete(f"{origin}/api/shows/{versions[1]['id']}")[0], 200)
        status, body = self.delete(f"{origin}/api/groups/{group}")
        self.assertEqual(status, 200)
        self.assertEqual(set(body["removed"]), {versions[0]["id"], versions[2]["id"]})
        self.assertEqual([m["id"] for m in self.m.all_shows()], [other["id"]])
        self.assertEqual(self.delete(f"{origin}/api/groups/{group}")[0], 404)
        self.assertEqual(self.delete(f"{origin}/api/groups/%2e%2e")[0], 404)
        with patch.object(self.m.shutil, "rmtree", side_effect=PermissionError("denied")):
            self.assertEqual(self.delete(f"{origin}/api/groups/{other['group']}")[0], 500)
        self.assertEqual([m["id"] for m in self.m.all_shows()], [other["id"]])

    # Closest existing case: test_a_full_pool_takes_a_port_from_a_stopped_show_then_the_oldest,
    # where a stopped show loses its port.  Here it loses its place on the
    # stage, on a timer, and the distinct failure is removing a server that
    # was only restarting.
    def test_a_stopped_live_show_remains_after_the_wait(self):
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
        self.assertEqual(self.m.sweep(now=5000 + 30 * 60), [])
        self.assertEqual(self.titles(), ["files", "running", "stopped"])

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
