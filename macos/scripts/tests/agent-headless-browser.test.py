"""Separate verification browser; no real browser is launched by these tests.

Closest tests: agent-workspace.test.py endpoint ownership/launch failures.
These protect a separate headless profile with no desktop operations.
"""
import importlib.machinery
import importlib.util
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / 'agent-headless-browser'


class HeadlessTest(unittest.TestCase):
    def setUp(self):
        loader = importlib.machinery.SourceFileLoader('headless', str(SCRIPT))
        self.m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(self.m)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.m.STATE = Path(temp.name)

    def test_ready_requires_owned_headless_listener(self):
        profile = str(self.m.PROFILE)
        command = f'/Applications/Brave Browser.app/Contents/MacOS/Brave Browser --headless=new --user-data-dir={profile} --remote-debugging-port={self.m.PORT}'
        for owner, good in [(command, True), (command.replace('--headless=new', ''), False), (command.replace(profile, profile + '-other'), False)]:
            with self.subTest(owner=owner), patch.object(self.m.urllib.request, 'urlopen', return_value=io.BytesIO(b'{"webSocketDebuggerUrl":"ws://127.0.0.1/test"}')), patch.object(self.m, 'run', side_effect=['123', owner]):
                if good:
                    self.assertTrue(self.m.ready())
                else:
                    with self.assertRaises(RuntimeError):
                        self.m.ready()

    def test_launches_headless_once_without_desktop_commands(self):
        with patch.object(self.m, 'ready', side_effect=[False, True, True]), patch.object(self.m.subprocess, 'Popen') as launch:
            self.m.ensure()
            self.m.ensure()
        self.assertEqual(launch.call_count, 1)
        command = launch.call_args.args[0]
        self.assertEqual(command[0], self.m.BRAVE)
        self.assertIn('--headless=new', command)
        self.assertIn(f'--user-data-dir={self.m.PROFILE}', command)
        self.assertIn(f'--remote-debugging-port={self.m.PORT}', command)
        self.assertNotIn('open', command)

    def test_visible_port_collision_is_refused_before_launch(self):
        with patch.object(self.m, 'PORT', 9333), patch.object(self.m, 'ready') as ready, patch.object(self.m.subprocess, 'Popen') as launch:
            with self.assertRaises(RuntimeError):
                self.m.ensure()
        ready.assert_not_called()
        launch.assert_not_called()


if __name__ == '__main__':
    unittest.main()
