"""The cold-cache guard stops one prompt into a big session whose cache expired.

Closest existing test is show-guard-hook.test.py, a Stop-hook judgment on a
final message. This is a UserPromptSubmit decision on idle time and context
size, with its own once-per-turn state, so it gets its own file.
"""
import importlib.util
import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "cold-cache-guard-hook.py"
NOW = datetime(2026, 12, 12, 12, 0, 0, tzinfo=timezone.utc)
AGENT_SHELL = {"ACP_MULTIPLEX_NAME": "Claude Agent @ somewhere"}


def turn(minutes_ago, tokens, sidechain=False):
    """One assistant row ending MINUTES_AGO with TOKENS of context."""
    stamp = (NOW - timedelta(minutes=minutes_ago)).isoformat().replace("+00:00", "Z")
    return {"type": "assistant", "timestamp": stamp, "isSidechain": sidechain,
            "message": {"usage": {"input_tokens": 10,
                                  "cache_read_input_tokens": tokens - 110,
                                  "cache_creation_input_tokens": 100,
                                  "output_tokens": 500}}}


class ColdCacheGuardTest(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("guard", SCRIPT)
        self.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.m)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.state = Path(self.tmp.name) / "state"
        self.transcript = Path(self.tmp.name) / "session.jsonl"

    def decide(self, rows, env=AGENT_SHELL, session="s1"):
        self.transcript.write_text("".join(json.dumps(r) + "\n" for r in rows))
        payload = {"session_id": session, "transcript_path": str(self.transcript),
                   "prompt": "carry on"}
        return self.m.decide(payload, env, NOW, self.state)

    def test_cold_big_session_is_blocked_with_the_numbers(self):
        reason = self.decide([turn(90, 150_000)])
        self.assertIn("90 min", reason)
        self.assertIn("150k", reason)
        self.assertIn("SPC c >", reason)
        self.assertIn("unsent", reason)

    def test_sending_again_goes_through(self):
        rows = [turn(90, 150_000)]
        self.assertIsNotNone(self.decide(rows))
        self.assertIsNone(self.decide(rows))

    def test_blocks_again_once_a_later_turn_goes_cold(self):
        self.assertIsNotNone(self.decide([turn(200, 150_000)]))
        self.assertIsNone(self.decide([turn(200, 150_000)]))
        self.assertIsNotNone(self.decide([turn(200, 150_000), turn(70, 160_000)]))

    def test_warm_cache_passes(self):
        self.assertIsNone(self.decide([turn(59, 150_000)]))

    def test_small_session_passes(self):
        self.assertIsNone(self.decide([turn(90, 59_000)]))

    def test_sidechain_rows_do_not_count_as_the_last_turn(self):
        rows = [turn(90, 150_000), turn(1, 20_000, sidechain=True)]
        self.assertIsNotNone(self.decide(rows))

    def test_headless_run_is_never_blocked(self):
        self.assertIsNone(self.decide([turn(90, 150_000)], env={}))
        self.assertIsNone(self.decide([turn(90, 150_000)],
                                      env={"CLAUDE_CODE_ENTRYPOINT": "sdk-cli"}))

    def test_terminal_session_is_guarded(self):
        reason = self.decide([turn(90, 150_000)], env={"CLAUDE_CODE_ENTRYPOINT": "cli"})
        self.assertIsNotNone(reason)
        self.assertNotIn("SPC c >", reason)

    def test_switch_off(self):
        env = dict(AGENT_SHELL, COLD_CACHE_GUARD="off")
        self.assertIsNone(self.decide([turn(90, 150_000)], env=env))

    def test_thresholds_come_from_the_environment(self):
        env = dict(AGENT_SHELL, COLD_CACHE_GUARD_IDLE_MIN="30",
                   COLD_CACHE_GUARD_MIN_TOKENS="10000")
        self.assertIsNotNone(self.decide([turn(31, 12_000)], env=env))

    def test_unreadable_transcript_passes(self):
        payload = {"session_id": "s1", "transcript_path": "/nonexistent/x.jsonl"}
        self.assertIsNone(self.m.decide(payload, AGENT_SHELL, NOW, self.state))
        self.transcript.write_text("not json\n{\"type\": \"user\"}\n")
        payload["transcript_path"] = str(self.transcript)
        self.assertIsNone(self.m.decide(payload, AGENT_SHELL, NOW, self.state))


if __name__ == "__main__":
    unittest.main()
