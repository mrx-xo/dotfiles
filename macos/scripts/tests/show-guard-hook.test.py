"""The show guard blocks an "open this page yourself" handoff and nothing else.

No existing test covers it; the other guard hooks (secrets, PRs) are
PreToolUse filters on a command, not a judgment on a final message.
"""
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "show-guard-hook.py"
BOARD = "~/casa/services/casa/design/movies/index.html"


def user(text):
    return {"type": "user", "message": {"content": [{"type": "text", "text": text}]}}


def says(text):
    return {"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}}


def ran(command):
    return {"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "Bash", "input": {"command": command}}]}}


def result():
    return {"type": "user", "message": {"content": [{"type": "tool_result", "content": "ok"}]}}


class ShowGuardTest(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("guard", SCRIPT)
        self.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.m)

    def test_open_the_file_handoff_is_blocked(self):
        rows = [user("draft it"), ran("python3 -m http.server 8931"), result(),
                says(f"Three drafts at `{BOARD}`.\n\nNext: open the board at `{BOARD}` and pick one.")]
        self.assertIsNotNone(self.m.decide({}, rows))

    def test_showing_it_in_the_same_turn_passes(self):
        for command in (f"agent-show {BOARD} --title Movies", "agent-open http://127.0.0.1:8795/"):
            rows = [user("draft it"), ran(command), result(),
                    says(f"Shown on the stage. Open `{BOARD}` if you want the source.")]
            self.assertIsNone(self.m.decide({}, rows), command)

    def test_a_show_from_an_earlier_turn_does_not_count(self):
        rows = [user("draft it"), ran(f"agent-show {BOARD}"), result(), says("Shown."),
                user("now a second one"), says("Done. Open `second.html` to see it.")]
        self.assertIsNotNone(self.m.decide({}, rows))

    def test_ordinary_file_talk_passes(self):
        for text in ("Edited `web/index.html:42` and the tests pass.",
                     "Open `src/auth.ts` and replace `verifyToken`.",
                     "The page is live at http://127.0.0.1:5181/movies."):
            self.assertIsNone(self.m.decide({}, [user("fix it"), says(text)]), text)

    def test_a_codex_transcript_is_read_the_same_way(self):
        def item(**payload):
            return {"type": "response_item", "payload": payload}

        asked = item(type="message", role="user", content=[{"type": "input_text", "text": "draft it"}])
        handoff = {"last_assistant_message": "Next: open the board at `board.html`."}
        self.assertIsNotNone(self.m.decide(handoff, [asked]))
        for call in (item(type="custom_tool_call", name="exec", input="agent-show board.html"),
                     item(type="function_call", name="shell", arguments='{"cmd": "agent-open http://x"}')):
            self.assertIsNone(self.m.decide(handoff, [asked, call]), call)
        self.assertIsNotNone(self.m.decide(handoff, [asked, call, asked]))

    def test_a_second_stop_is_never_blocked(self):
        rows = [user("draft it"), says("Open `board.html`.")]
        self.assertIsNone(self.m.decide({"stop_hook_active": True}, rows))

    def test_the_hook_message_wins_over_the_transcript(self):
        rows = [user("draft it"), says("All done.")]
        self.assertIsNotNone(
            self.m.decide({"last_assistant_message": "Open `board.html`."}, rows))

    def test_a_missing_transcript_allows_the_stop(self):
        with tempfile.TemporaryDirectory() as tmp:
            payload = json.dumps({"transcript_path": str(Path(tmp) / "gone.jsonl")})
            out = io.StringIO()
            with patch.object(self.m.sys, "stdin", io.StringIO(payload)), \
                    patch.object(self.m.sys, "stdout", out):
                self.assertEqual(self.m.main(), 0)
            self.assertEqual(out.getvalue(), "")


if __name__ == "__main__":
    unittest.main()
