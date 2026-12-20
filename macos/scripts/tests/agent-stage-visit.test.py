"""Explicit Stage visits; all browser mutations are simulated.

Closest existing coverage: agent-browser-newtab.test.py protects passive
publishing. A human visit must navigate/focus, including personal Brave.
"""
from concurrent.futures import ThreadPoolExecutor
import importlib.machinery
import importlib.util
from pathlib import Path
from types import SimpleNamespace
import tempfile
import time
import unittest
from unittest.mock import patch
import urllib.parse

SCRIPT = Path(__file__).resolve().parents[1] / 'agent-stage-visit'
ROOT = 'http://127.0.0.1:8795/'
TARGET = ROOT + '#show=one&view=phone'


def browser(pid=10, urls=(), active=False):
    return {'pid': pid, 'active': active, 'windows': [
        {'id': str(pid), 'tabs': [{'id': str(i), 'url': url} for i, url in enumerate(urls)]}]}


class StageVisitTest(unittest.TestCase):
    def setUp(self):
        loader = importlib.machinery.SourceFileLoader('stage_visit', str(SCRIPT))
        self.m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(self.m)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.m.STATE = Path(temp.name)
        stage = SimpleNamespace(PORT=8795, LOOPBACK=('localhost', '127.0.0.1', '::1'),
                                tailnet_origin=lambda **_: 'https://stage.example.ts.net:8795')
        def destination(url):
            parsed = urllib.parse.urlsplit(url)
            if parsed.hostname not in (*stage.LOOPBACK, 'stage.example.ts.net') or parsed.port != 8795:
                return None
            return urllib.parse.urlunsplit(('http', '127.0.0.1:8795', '/', parsed.query, parsed.fragment))
        self.addCleanup(patch.stopall)
        patch.object(self.m, 'helper', return_value=SimpleNamespace(
            stage_module=lambda: stage, stage_destination=destination)).start()

    def test_reuses_exact_stage_in_any_brave_before_frontmost_stage(self):
        for urls, expected in [([ROOT + '#show=other', TARGET], '1'),
                               ([ROOT + '#show=other'], '0')]:
            with self.subTest(urls=urls):
                browsers = [browser(20, [ROOT + '#show=frontmost'], True), browser(10, urls)]
                choice = self.m.choose_tab(browsers, TARGET)
                if len(urls) == 2:
                    self.assertEqual((choice['pid'], choice['tab']), (10, expected))
                else:
                    self.assertEqual((choice['pid'], choice['tab']), (20, '0'))
                self.assertEqual(choice['url'], TARGET)

    def test_reuses_tailnet_shell_and_preserves_exact_view_on_its_origin(self):
        old = 'https://stage.example.ts.net:8795/#show=old'
        choice = self.m.choose_tab([browser(urls=[old])], TARGET)
        self.assertEqual(choice['url'], 'https://stage.example.ts.net:8795/#show=one&view=phone')
        self.assertEqual(choice['expectedUrl'], old)
        self.assertFalse(self.m.stage_shell(ROOT + 's/old/index.html'))
        self.assertFalse(self.m.stage_shell('http://127.0.0.1:8830/'))

    def test_missing_stage_uses_existing_window_or_windowless_process(self):
        choice = self.m.choose_tab([browser(urls=['https://example.com/'])], TARGET)
        self.assertEqual(choice, {'pid': 10, 'window': '10', 'url': TARGET})
        choice = self.m.choose_tab([{'pid': 20, 'windows': []}], TARGET)
        self.assertEqual(choice, {'pid': 20, 'url': TARGET})

    def test_visits_existing_stage_without_launching(self):
        with patch.object(self.m, 'inventory', return_value=[browser(urls=[ROOT])]), \
             patch.object(self.m, 'launch_browser') as launch, \
             patch.object(self.m, 'native', return_value={'ok': True, 'reused': True}) as native:
            self.m.visit(TARGET)
            launch.assert_not_called()
            self.assertEqual(native.call_args.args[0]['tab'], '0')
            self.assertEqual(native.call_args.args[0]['url'], TARGET)

    def test_cold_start_reuses_its_initial_blank_tab(self):
        with patch.object(self.m, 'inventory', side_effect=[[], [browser(urls=['brave://newtab/'])]]), \
             patch.object(self.m, 'launch_browser') as launch, \
             patch.object(self.m, 'native', return_value={'ok': True}) as native:
            self.m.visit(TARGET)
            launch.assert_called_once()
            self.assertEqual(native.call_args.args[0]['expectedUrl'], 'brave://newtab/')
            self.assertEqual(native.call_args.args[0]['tab'], '0')

    def test_inspection_or_navigation_failure_never_launches_fallback(self):
        with patch.object(self.m, 'launch_browser') as launch:
            with patch.object(self.m, 'inventory', side_effect=RuntimeError('inspection failed')):
                with self.assertRaises(RuntimeError):
                    self.m.visit(TARGET)
            with patch.object(self.m, 'inventory', return_value=[browser(urls=[ROOT])]), \
                 patch.object(self.m, 'native', side_effect=RuntimeError('closed tab')):
                with self.assertRaises(RuntimeError):
                    self.m.visit(TARGET)
            launch.assert_not_called()

    def test_incomplete_inventory_is_not_treated_as_missing_stage(self):
        for data in [None, {}, [{}], [{'pid': 1, 'windows': [{}]}],
                     [{'pid': 1, 'windows': [{'id': 'w', 'tabs': [{'id': 't'}]}]}]]:
            with self.subTest(data=data), patch.object(self.m, 'browser_pids', return_value=[1]), \
                 patch.object(self.m, 'native', return_value=data):
                with self.assertRaises(RuntimeError):
                    self.m.inventory()

    def test_repeated_visits_create_only_one_stage_tab(self):
        browsers = [browser(urls=['https://example.com/'])]
        creations = []
        def navigate(request):
            time.sleep(0.01)
            if 'tab' not in request:
                creations.append(request)
                browsers[0]['windows'][0]['tabs'].append({'id': 'stage', 'url': request['url']})
            return {'ok': True}
        with patch.object(self.m, 'inventory', side_effect=lambda: browsers), \
             patch.object(self.m, 'native', side_effect=navigate):
            with ThreadPoolExecutor(max_workers=4) as pool:
                list(pool.map(self.m.visit, [TARGET] * 4))
        self.assertEqual(len(creations), 1)

    def test_process_inventory_excludes_headless_and_helper_processes(self):
        exe = '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser'
        processes = f'10 {exe}\n20 {exe} --user-data-dir=/tmp/agent\n30 {exe} --headless=new\n40 /tmp/Brave Browser Helper\n'
        with patch.object(self.m.subprocess, 'run', return_value=SimpleNamespace(stdout=processes)):
            self.assertEqual(self.m.browser_pids(), [10, 20])


if __name__ == '__main__':
    unittest.main()
