"""Direct open bypass regression; cmd_show tests don't reach this entrypoint."""
import importlib.machinery
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / 'agent-browser-newtab'


class NewTabTest(unittest.TestCase):
    def setUp(self):
        loader = importlib.machinery.SourceFileLoader('newtab', str(SCRIPT))
        self.m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(self.m)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.m.STATE = Path(temp.name)

    def test_direct_stage_and_preview_links_reuse_without_navigation(self):
        for url in ['http://127.0.0.1:8795/#show=other', 'http://localhost:8795/s/abc/index.html', 'http://127.0.0.1:8830/']:
            with self.subTest(url=url), patch.object(self.m, 'stage_present', return_value=True), patch.object(self.m, 'create_page') as create:
                self.assertEqual(self.m.open_url(url), 0)
                create.assert_not_called()

    def test_unknown_stage_state_never_creates_a_tab(self):
        with patch.object(self.m, 'stage_present', return_value=None), patch.object(self.m, 'create_page') as create:
            with self.assertRaises(RuntimeError):
                self.m.open_url('http://127.0.0.1:8795/')
            create.assert_not_called()

    def test_missing_stage_opens_shell_and_nonstage_url_still_opens(self):
        with patch.object(self.m, 'stage_present', return_value=False), patch.object(self.m, 'create_page', return_value=0) as create:
            self.m.open_url('http://127.0.0.1:8795/s/abc/index.html')
            create.assert_called_once_with('http://127.0.0.1:8795/#show=abc')
        with patch.object(self.m, 'create_page', return_value=0) as create:
            self.m.open_url('https://example.com/')
            create.assert_called_once_with('https://example.com/')
        with patch.object(self.m, 'STAGE_SCRIPT', self.m.STATE / 'absent.py'), \
             patch.object(self.m, 'stage_module', side_effect=AssertionError), \
             patch.object(self.m, 'create_page', return_value=0) as create:
            self.assertEqual(self.m.open_url('https://example.com/'), 0)
            create.assert_called_once_with('https://example.com/')

    def test_tailnet_shell_and_preview_keep_show_identity(self):
        stage = self.m.stage_module()
        def origin(port=None, **kwargs):
            return {None: 'https://stage.example.ts.net', 8830: 'https://stage.example.ts.net:8830',
                    8000: 'https://stage.example.ts.net:8000'}.get(port)
        with patch.object(stage, 'tailnet_origin', side_effect=origin):
            for url, expected in [
                ('https://stage.example.ts.net/#show=abc', 'http://127.0.0.1:8795/#show=abc'),
                ('https://stage.example.ts.net/s/abc/index.html', 'http://127.0.0.1:8795/#show=abc'),
                ('https://stage.example.ts.net:8830/', 'http://127.0.0.1:8795/'),
                ('https://stage.example.ts.net:8000/', None),
            ]:
                with self.subTest(url=url):
                    self.assertEqual(self.m.stage_destination(url), expected)

    # Closest: successful tailnet classification above. Discovery failure
    # must not turn a possible Stage link into an unrestricted browser open.
    def test_tailnet_discovery_failure_refuses_open_but_ordinary_web_still_works(self):
        import subprocess
        stage = self.m.stage_module()
        with patch.object(stage.subprocess, 'run', side_effect=subprocess.TimeoutExpired('tailscale', 3)), patch.object(self.m, 'create_page', return_value=0) as create:
            with self.assertRaises(RuntimeError):
                self.m.open_url('https://stage.example.ts.net:8795/#show=abc')
            create.assert_not_called()
            self.assertEqual(self.m.open_url('https://example.com/'), 0)
            create.assert_called_once_with('https://example.com/')

    def test_parallel_direct_opens_create_one_shell(self):
        from concurrent.futures import ThreadPoolExecutor
        import time
        opened = []
        def create(url):
            time.sleep(0.05)
            opened.append(url)
            return 0
        with patch.object(self.m, 'stage_present', side_effect=lambda: bool(opened)), patch.object(self.m, 'create_page', side_effect=create):
            with ThreadPoolExecutor(max_workers=4) as pool:
                self.assertEqual(list(pool.map(self.m.open_url, ['http://127.0.0.1:8795/'] * 4)), [0] * 4)
        self.assertEqual(len(opened), 1)


if __name__ == '__main__':
    unittest.main()
