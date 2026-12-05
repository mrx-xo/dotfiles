"""Windows transport cases; existing Bash suites own the policy tables."""
import json
import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest

GUARD = Path(__file__).resolve().parents[1] / "agent-guard.py"
spec = importlib.util.spec_from_file_location("installer", GUARD.with_name("install-agent-tools.py"))
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class Installation(unittest.TestCase):
    def test_repairs_owned_hooks_without_changing_other_hooks(self):
        adapter = "C:/example/agent-guard.py"
        other = {"type": "command", "command": "existing-user-hook"}
        stale = {"type": "command", "command": f'"old-python.exe" "{adapter}" secret'}
        groups = [{"matcher": "custom", "hooks": [other, stale]}]
        commands = {p: f'"new-python.exe" "{adapter}" {p}' for p in ("secret", "pr")}
        repaired = installer.merge_guards(groups, adapter, commands, windows=True)
        self.assertEqual(repaired[0], {"matcher": "custom", "hooks": [other]})
        self.assertEqual(len(repaired), 3)
        self.assertIn("Bash", repaired[1]["matcher"])
        self.assertEqual(repaired[1]["hooks"][0]["commandWindows"], "& " + commands["secret"])
        self.assertEqual(installer.merge_guards(repaired, adapter, commands, windows=True), repaired)

    def test_keeps_a_different_guard_installation(self):
        groups = [{"matcher": "Bash", "hooks": [{"command": '"python" "C:/other/agent-guard.py" secret'}]}]
        commands = {p: f'"python" "C:/example/agent-guard.py" {p}' for p in ("secret", "pr")}
        repaired = installer.merge_guards(groups, "C:/example/agent-guard.py", commands, windows=False)
        self.assertEqual(repaired[0], groups[0])
        self.assertNotIn("commandWindows", repaired[1]["hooks"][0])


class Guard(unittest.TestCase):
    def decision(self, policy, tool, value, field="command"):
        result = subprocess.run(
            [sys.executable, str(GUARD), policy],
            input=json.dumps({"tool_name": tool, "tool_input": {field: value}}),
            capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout or "{}")
        return data.get("hookSpecificOutput", {}).get("permissionDecision")

    def test_pr_transport(self):
        for tool, field, cmd, denied in [
            ("Bash", "command", "gh pr create --title example", True),
            ("exec_command", "cmd", "gh pr create --title example", True),
            ("Bash", "command", "gh.exe pr create --title example", True),
            ("Bash", "command", "GH.EXE pr create --title example", True),
            ("Bash", "command", "C:\\Tools\\gh.exe pr create --title example", True),
            ("Bash", "command", ".\\tools\\gh.exe pr create --title example", True),
            ("Bash", "command", "& 'C:\\Program Files\\GitHub CLI\\gh.exe' pr create", True),
            ("Bash", "command", "gh pr view 1", False),
            ("Bash", "command", "agent-pr open --handoff h.md --route r.json", False),
            ("Bash", "command", "agent-pr.cmd open --handoff h.md --route r.json", False),
        ]:
            with self.subTest(tool=tool, cmd=cmd):
                self.assertEqual(self.decision("pr", tool, cmd, field), "deny" if denied else None)

    def test_windows_secret_reads(self):
        for tool, field, cmd, denied in [
            ("Bash", "command", "Get-Content -LiteralPath 'C:\\Users\\example\\.codex\\auth.json'", True),
            ("exec_command", "cmd", "gc .env", True),
            ("Bash", "command", "type .env", True),
            ("Bash", "command", "[IO.File]::ReadAllText('.env')", True),
            ("Bash", "command", "Write-Output $env:EXAMPLE_API_KEY", True),
            ("Bash", "command", "$env:EXAMPLE_API_KEY", True),
            ("Bash", "command", "Get-Content .env.example", False),
            ("Bash", "command", "Get-Content README.md", False),
            ("Read", "file_path", "C:\\Users\\example\\.ssh\\id_ed25519", True),
            ("Read", "file_path", "C:\\Users\\example\\.ssh\\id_ed25519.pub", False),
        ]:
            with self.subTest(tool=tool, cmd=cmd):
                self.assertEqual(self.decision("secret", tool, cmd, field), "deny" if denied else None)


if __name__ == "__main__":
    unittest.main()
