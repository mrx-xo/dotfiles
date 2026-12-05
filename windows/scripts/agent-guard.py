"""Run the shared guard policies for native Windows agent tools.

This is a mistake guard, not a shell parser or security sandbox. The shared
Bash policies remain the authority; this adapter handles Windows transport.
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


def deny(reason):
    # JSON survives PowerShell's native-process exit-code translation.
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": "deny",
        "permissionDecisionReason": reason}}))


def normalize(event):
    event = dict(event)
    args = dict(event.get("tool_input") or {})
    tool = event.get("tool_name", "")
    if tool in ("exec_command", "shell_command", "shell"):
        tool = "Bash"
    event["tool_name"] = tool
    if tool == "Bash":
        cmd = args.get("command", args.get("cmd", ""))
        if isinstance(cmd, list):
            cmd = " ".join(cmd)
        cmd = cmd.replace("\\", "/").replace("\r\n", "\n").replace("\n", "; ")
        # Quoted absolute executables and PowerShell's call operator.
        cmd = re.sub(r'''(?i)(^|[\s;&|(])(?:["'][^"'\n]*/|[^\s"';&|]*/|["'])?(gh|tea|curl|agent-pr)(?:\.exe|\.cmd|\.ps1)?["']?(?=\s|$)''',
                     lambda match: match.group(1) + match.group(2).lower(), cmd)
        cmd = re.sub(r"(?i)\b(Get-Content|gc|type)\b", "cat", cmd)
        cmd = re.sub(r"(?i)\[(?:System\.)?IO\.File\]::ReadAll(?:Text|Lines|Bytes)\s*\(", "cat ", cmd)
        args["command"] = cmd
    elif tool == "Read":
        args["file_path"] = args.get("file_path", "").replace("\\", "/")
    event["tool_input"] = args
    return event


def main():
    policy = sys.argv[1]
    if policy not in ("pr", "secret"):
        raise ValueError("unknown policy")
    event = normalize(json.load(sys.stdin))
    if policy == "secret" and event.get("tool_name") == "Bash":
        # Bare PowerShell expressions also print values without Write-Output.
        cmd = event["tool_input"]["command"]
        env_print = r'''(?i)(?:^|[;|&])\s*(?:(?:Write-Output|Write-Host|echo)\s+)?["']?\$env:[\w]*(?:KEY|TOKEN|SECRET|PASS)[\w]*\b(?!\w)(?!\s*=)'''
        if re.search(env_print, cmd):
            deny("secret-guard: printing a credential environment variable is blocked.")
            return
    bash = Path(os.environ.get("ProgramFiles", "C:/Program Files")) / "Git/bin/bash.exe"
    if not bash.is_file() or not shutil.which("jq"):
        deny("agent-guard: Git Bash or jq is missing; repair the Windows agent tools installation.")
        return
    source = Path(__file__).resolve().parents[2] / "macos/scripts" / (policy + "-guard-hook.sh")
    result = subprocess.run([str(bash), "--noprofile", "--norc", "-c", source.read_text(encoding="utf-8")],
                            input=json.dumps(event), capture_output=True, text=True,
                            encoding="utf-8", timeout=8)
    if result.returncode == 2:
        # The shared policies emit fixed reasons and never echo their input.
        deny(result.stderr.strip())
    elif result.returncode:
        deny("agent-guard: the shared policy failed; repair the Windows agent tools installation.")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Do not expose input or subprocess arguments, even on malformed input.
        deny("agent-guard: could not evaluate the tool call; check the Windows guard installation.")
