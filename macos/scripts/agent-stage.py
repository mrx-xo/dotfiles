#!/usr/bin/env python3
"""Forward legacy commands and existing launchd jobs to the Stage checkout."""
import os
from pathlib import Path
import sys

if __name__ == "__main__":
    script = Path.home() / "src/stage/agent-stage.py"
    os.execv(sys.executable, [sys.executable, str(script), *sys.argv[1:]])
