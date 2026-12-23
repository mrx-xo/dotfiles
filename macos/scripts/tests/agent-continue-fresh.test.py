"""Continuation drafts: bounded public conversation, cached handoff, exact cwd.

Closest coverage: cold-cache-guard-hook.test.py only tests blocking/retrying;
agent-recall's summarizer tests search summaries, not continuation or budgets.
These cases protect data selection, reuse, and the no-tools worker boundary.
"""
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "agent-continue-fresh.py"
spec = importlib.util.spec_from_file_location("continuation", SCRIPT)
m = importlib.util.module_from_spec(spec)
if SCRIPT.exists():
    spec.loader.exec_module(m)


def conversation(*messages):
    return "\n".join(f"## {role} (2026-12-21 10:00:00)\n\n{text}\n"
                     for role, text in messages)


class ContinuationTest(unittest.TestCase):
    def test_only_public_messages_reach_worker(self):
        raw = conversation(
            ("User", "Fix the widget.\n### Requirements\nKeep keyboard support."),
            ("Agent's Thoughts", "PRIVATE_THOUGHT"),
            ("Agent", "Changed widget.el.\n### Tool Call [completed]: Read\n```\n## User (2026-12-21 10:00:00)\nTOOL_DUMP\n```"),
            ("Agent", "Tests passed.\n```text\n## User (not a turn)\n```"))
        cleaned = m.clean_transcript(raw)
        self.assertIn("Keep keyboard support", cleaned)
        self.assertIn("Changed widget.el", cleaned)
        self.assertIn("Tests passed", cleaned)
        self.assertNotIn("PRIVATE_THOUGHT", cleaned)
        self.assertNotIn("TOOL_DUMP", cleaned)
        # A malformed public fence must never swallow a private boundary.
        malformed = conversation(("Agent", "```text\nunclosed public example"),
                                 ("Agent's Thoughts", "PRIVATE_THOUGHT"),
                                 ("Agent", "Final public answer"))
        self.assertNotIn("PRIVATE_THOUGHT", m.clean_transcript(malformed))
        self.assertIn("Final public answer", m.clean_transcript(malformed))

    def test_large_input_keeps_goal_and_latest_with_visible_omission(self):
        text = "ORIGINAL_GOAL\n" + "middle " * 12000 + "\nLATEST_DECISION"
        selected, omitted = m.select_context(text)
        self.assertLessEqual(len(selected), m.MAX_CONTEXT_CHARS)
        self.assertIn("ORIGINAL_GOAL", selected)
        self.assertIn("LATEST_DECISION", selected)
        self.assertTrue(omitted)

    def test_draft_reuses_checkpoint_but_rebuilds_workspace_and_instruction(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            transcript = root / "chat.md"
            transcript.write_text(conversation(("User", "Fix widget"), ("Agent", "Done")))
            request = {"transcript": str(transcript), "cwd": directory, "instruction": "commit"}
            with patch.object(m, "summarize", return_value=("Goal: fix widget. Status: done.", 0.001)) as summarize:
                first = m.prepare(request, root / "cache")
                request["instruction"] = "review first"
                second = m.prepare(request, root / "cache")
                self.assertEqual(summarize.call_count, 1)
                self.assertIn("Goal: fix widget", first["draft"])
                self.assertTrue(second["cached"])
                self.assertTrue(second["draft"].endswith("review first"))
                self.assertEqual(second["cost"], 0)
                self.assertIn(directory, second["draft"])
                self.assertIn(str(transcript), second["draft"])
                transcript.write_text(transcript.read_text() + conversation(("User", "Keep mouse support")))
                m.prepare(request, root / "cache")
                worker_input = summarize.call_args.args[0]
                self.assertIn("Previous checkpoint", worker_input)
                self.assertIn("Keep mouse support", worker_input)
                self.assertNotIn("## Agent (", worker_input)
                # A changed transcript must not reuse a stale checkpoint.
                transcript.write_text(conversation(("User", "Different task")))
                m.prepare(request, root / "cache")
                self.assertEqual(summarize.call_count, 3)

    def test_empty_and_oversized_worker_output_fail_without_checkpoint(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            transcript = root / "chat.md"
            transcript.write_text(conversation(("User", "Fix widget")))
            for summary in ("", "word " * 1500):
                with self.subTest(summary_length=len(summary)), patch.object(m, "summarize", return_value=(summary, 0)):
                    with self.assertRaises(ValueError):
                        m.prepare({"transcript": str(transcript), "cwd": directory}, root / "cache")
            self.assertFalse(list((root / "cache").glob("*.json")))

    def test_worker_is_isolated_and_receives_prompt_over_stdin(self):
        events = '\n'.join(json.dumps(event) for event in [
            {"type": "text", "part": {"text": "Goal: fix widget."}},
            {"type": "step_finish", "part": {"cost": 0.0003, "reason": "stop"}}])
        def run(command, **kwargs):
            self.assertIn("--pure", command)
            self.assertIn("openrouter/qwen/qwen3.7-flash", command)
            self.assertNotIn("SOURCE_TEXT", " ".join(command))
            self.assertIn("SOURCE_TEXT", kwargs["input"])
            self.assertLessEqual(kwargs["timeout"], 90)
            config = json.loads(Path(kwargs["env"]["OPENCODE_CONFIG"]).read_text())
            self.assertEqual(config["agent"]["handoff"]["permission"], {"*": "deny"})
            self.assertEqual(config["agent"]["handoff"]["tools"], {"*": False})
            return subprocess.CompletedProcess(command, 0, events, "")
        with patch.object(m.subprocess, "run", side_effect=run):
            summary, cost = m.summarize("SOURCE_TEXT")
        self.assertEqual(summary, "Goal: fix widget.")
        self.assertEqual(cost, 0.0003)

    def test_worker_errors_and_tool_requests_are_not_accepted_as_handoffs(self):
        for event in [{"type": "error", "error": {"name": "Unavailable"}},
                      {"type": "tool_use", "part": {"tool": "bash"}},
                      {"type": "step_finish", "part": {"reason": "length"}}]:
            with self.subTest(event=event), patch.object(m.subprocess, "run", return_value=
                    subprocess.CompletedProcess([], 0, json.dumps(event), "")):
                with self.assertRaises(ValueError):
                    m.summarize("source")


if __name__ == "__main__":
    unittest.main()
