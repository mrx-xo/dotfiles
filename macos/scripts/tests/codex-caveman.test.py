"""The ACP wrapper must preserve argument boundaries and executable choice."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import tomllib
import unittest

WRAPPER = Path(__file__).resolve().parents[1] / "codex-caveman"


class CodexCavemanTest(unittest.TestCase):
    def test_forwards_to_selected_codex_with_process_local_route(self):
        with tempfile.TemporaryDirectory() as root:
            binary = Path(root) / "codex with spaces"
            binary.write_text("#!/usr/bin/env python3\nimport json,sys\nprint(json.dumps(sys.argv[1:]))\n")
            binary.chmod(0o700)
            result = subprocess.run(
                [str(WRAPPER), "app-server", "-c", 'model="unchanged model"'],
                env={**os.environ, "CAVEMAN_CODEX_EXECUTABLE": str(binary)},
                text=True, capture_output=True, check=True,
            )
            args = json.loads(result.stdout)
            self.assertEqual(args[:3], ["-c", 'model_provider="caveman"', "-c"])
            provider = tomllib.loads(args[3])["model_providers"]["caveman"]
            self.assertEqual(provider["base_url"], "http://127.0.0.1:8787/chatgpt")
            self.assertTrue(provider["requires_openai_auth"])
            self.assertFalse(provider["supports_websockets"])
            self.assertEqual(provider["wire_api"], "responses")
            self.assertEqual(provider["http_headers"], {"x-cave-agent": "codex"})
            self.assertEqual(args[4:], ["app-server", "-c", 'model="unchanged model"'])


if __name__ == "__main__":
    unittest.main()
