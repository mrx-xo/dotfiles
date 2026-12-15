"""Lifecycle contracts absent from the existing registry/deletion suite.

Closest cases: manifest_validation_precedes_publication and
remove_whole_show_includes_all_revisions_and_preserves_other_groups. These
tests add process ownership and milestone decisions, separate failure modes.
"""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.request
import urllib.error
from http.server import ThreadingHTTPServer
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / 'agent-stage.py'


class LifecycleTest(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location('stage', SCRIPT)
        self.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.m)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.m.STATE = self.root / 'state'
        self.m.SHOWS = self.m.STATE / 'shows'
        self.manifest = self.root / 'stage.json'
        self.data = {'key':'feature-preview', 'lifecycle': {'purpose':'Review layout', 'feature':'test-feature', 'retire_after':'dev'},
                     'runtime': {'argv':[sys.executable, '-m', 'http.server', '19191'], 'cwd':str(self.root)}}

    def show(self, **changes):
        self.data.update(changes)
        self.manifest.write_text(json.dumps(self.data))
        return self.m.create_show('http://127.0.0.1:19191', manifest=str(self.manifest))

    def test_invalid_recipe_or_lifecycle_never_publishes(self):
        for field, value in [('runtime', {'argv':'npm run dev', 'cwd':str(self.root)}),
                             ('lifecycle', {'purpose':'x', 'retire_after':'maybe'}),
                             ('lifecycle', {'purpose':'x', 'retire_after':'dev', 'retain':'false'})]:
            with self.subTest(field=field, value=value):
                original = self.data[field]
                with self.assertRaises(SystemExit): self.show(**{field:value})
                self.data[field] = original
        self.manifest.write_text(json.dumps(self.data))
        with self.assertRaises(SystemExit):
            self.m.create_show('http://127.0.0.1:5173', manifest=str(self.manifest))
        self.assertEqual(self.m.all_shows(), [])

    def test_last_revision_owns_cleanup_and_failure_keeps_reference(self):
        a, b = self.show(), self.show()
        self.assertEqual(a['runtime']['id'], b['runtime']['id'])
        with patch.object(self.m.runtime, 'cleanup') as cleanup:
            self.m.remove_show(a['id'])
            cleanup.assert_not_called()
            cleanup.side_effect = OSError('cannot stop owned job')
            with self.assertRaises(OSError): self.m.remove_show(b['id'])
            self.assertEqual([m['id'] for m in self.m.all_shows()], [b['id']])
            cleanup.side_effect = None
            self.assertEqual(self.m.clear_all(), [b['id']])
        self.assertTrue(self.manifest.exists(), 'original source must survive')

    def test_milestone_requires_matching_condition_and_respects_any_retained_revision(self):
        old = self.show()
        kept = self.show(lifecycle={'purpose':'Compare', 'retire_after':'dev', 'retain':True})
        with self.assertRaises(ValueError): self.m.retire_group(old['group'], 'dev', 'Verified in dev')
        with patch.object(self.m.runtime, 'cleanup'):
            self.m.remove_show(kept['id'])
            with self.assertRaises(ValueError): self.m.retire_group(old['group'], 'superseded', 'Another sketch')
            with self.assertRaises(ValueError): self.m.retire_group(old['group'], 'dev', '')
            removed = self.m.retire_group(old['group'], 'dev', 'Verified the layout in dev')
        self.assertEqual(removed, [old['id']])
        receipts = list((self.m.STATE / 'retired').glob('*.json'))
        self.assertEqual(len(receipts), 1)
        self.assertEqual(json.loads(receipts[0].read_text())['evidence'], 'Verified the layout in dev')

    def test_unmanaged_show_cannot_be_started_and_new_recipe_has_distinct_owner(self):
        unmanaged = self.m.create_show('http://127.0.0.1:19192')
        with self.assertRaises(ValueError): self.m.runtime_action(unmanaged['id'], 'start')
        first = self.show()
        second = self.show(runtime={'argv':[sys.executable, '-m', 'http.server', '19191', '--bind','127.0.0.1'], 'cwd':str(self.root)})
        self.assertNotEqual(first['runtime']['id'], second['runtime']['id'])

    def test_launchd_refuses_foreign_listener_and_uses_only_owned_job(self):
        show = self.show()
        rt = self.m.runtime
        with patch.object(rt, 'job', return_value=None), patch.object(rt, 'listeners', return_value={4321}), patch.object(rt, 'launchctl') as ctl:
            with self.assertRaises(OSError): rt.action(self.m.STATE, show['runtime'], 'start')
            ctl.assert_not_called()
        calls = []
        def ctl(*args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, '', '')
        with patch.object(rt, 'job', side_effect=[{'pid':123}, None, None]), patch.object(rt, 'listeners', return_value=set()), patch.object(rt, 'launchctl', side_effect=ctl):
            rt.action(self.m.STATE, show['runtime'], 'stop')
        self.assertEqual(calls[0], ('bootout', f'gui/{os.getuid()}/' + rt.label(show['runtime'])))

    def test_http_controls_hide_recipes_and_refuse_foreign_origins(self):
        show = self.show()
        server = ThreadingHTTPServer(('127.0.0.1',0), self.m.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        origin = f'http://127.0.0.1:{server.server_port}'
        observed = {'state':'stopped','message':'Preview is stopped.'}
        with patch.object(self.m.runtime, 'status', return_value=observed):
            with urllib.request.urlopen(origin + '/api/shows') as response:
                listing = json.load(response)
        self.assertNotIn('runtime',listing[0])
        self.assertEqual(listing[0]['runtime_status'],observed)
        self.assertEqual(listing[0]['lifecycle']['purpose'],'Review layout')
        self.assertIn('runtime',self.m.all_shows()[0], 'HTTP redaction must not mutate saved state')
        url = origin + '/api/runtime/' + show['id'] + '/start'
        with patch.object(self.m.runtime, 'action', return_value=observed) as action:
            with self.assertRaises(urllib.error.HTTPError) as caught:
                urllib.request.urlopen(urllib.request.Request(url, data=b'', headers={'Origin':'https://foreign.example'}))
            self.assertEqual(caught.exception.code,403)
            action.assert_not_called()
            with urllib.request.urlopen(urllib.request.Request(url,data=b'')) as response:
                self.assertEqual(json.load(response)['runtime_status'],observed)
            action.assert_called_once_with(self.m.STATE,show['runtime'],'start')
            action.side_effect = OSError('Port belongs to another server')
            with self.assertRaises(urllib.error.HTTPError) as caught:
                urllib.request.urlopen(urllib.request.Request(url,data=b''))
            self.assertEqual(caught.exception.code,409)
        self.assertTrue((self.m.SHOWS / show['id'] / 'meta.json').exists())

    # Closest: launchd_refuses_foreign_listener protects ownership, not the
    # scheduling gap between bootstrap acceptance and the child's appearance.
    def test_bootstrap_waits_for_scheduled_job_before_reporting_failure(self):
        show = self.show()
        rt = self.m.runtime
        observations = [{'state':'failed','message':'No process yet'}, {'state':'running','message':'Ready'}]
        with patch.object(rt, 'job', return_value=None), patch.object(rt, 'listeners', return_value=set()), \
             patch.object(rt, 'launchctl', return_value=subprocess.CompletedProcess([],0,'','')) as ctl, \
             patch.object(rt, 'status', side_effect=observations), patch.object(rt.time, 'sleep'):
            self.assertEqual(rt.action(self.m.STATE, show['runtime'], 'start')['state'],'running')
        self.assertEqual(ctl.call_count,1,'a scheduling delay must not launch a duplicate job')
        with patch.object(rt, 'job', return_value=None), patch.object(rt, 'listeners', return_value=set()), \
             patch.object(rt, 'launchctl', return_value=subprocess.CompletedProcess([],0,'','')), \
             patch.object(rt, 'status', return_value={'state':'failed','message':'Preview exited'}), \
             patch.object(rt.time, 'monotonic', side_effect=[0,9]):
            with self.assertRaisesRegex(OSError,'Preview exited'):
                rt.action(self.m.STATE, show['runtime'], 'start')


if __name__ == '__main__': unittest.main()
