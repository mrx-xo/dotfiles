"""Exercise the re-review item without affecting the desktop or opening Emacs."""
import os
import pathlib
import subprocess
import tempfile
import unittest

PLUGIN = pathlib.Path(__file__).parents[1] / "plugins" / "review-ready.sh"


class ReviewReadyTest(unittest.TestCase):
    def test_count_and_reload(self):
        with tempfile.TemporaryDirectory() as home:
            root = pathlib.Path(home)
            bar = root / "sketchybar"
            bar.write_text('#!/bin/sh\necho "$@"\n')
            bar.chmod(0o755)
            count = root / ".emacs.d/var/review-alerts/count"
            count.parent.mkdir(parents=True)
            for value, expected in [(None, "drawing=off"), ("1", "drawing=on label=1 review"),
                                    ("2", "drawing=on label=2 reviews"), ("0", "drawing=off"),
                                    ("oops", "drawing=off")]:
                with self.subTest(value=value):
                    if value is not None:
                        count.write_text(value + "\n")
                    output = subprocess.check_output(
                        ["bash", str(PLUGIN)], text=True,
                        env={"HOME": home, "PATH": home + os.pathsep + "/usr/bin:/bin"})
                    self.assertEqual(output.strip(), "--set review_ready " + expected)


if __name__ == "__main__":
    unittest.main()
