"""Install Windows launchers, personal skill junctions, and reviewed guards.

Run with an installed Python 3.11+. Source repositories are supplied locally;
this installer never fetches credentials or changes generated AGENTS.md.
"""
import ctypes
import datetime
import json
import os
from pathlib import Path
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
import tomllib
import winreg

ROOT = Path(__file__).resolve().parents[2]
PROFILE = Path.home()
BIN = PROFILE / ".local/bin"
BACKUP = PROFILE / ".local/state/agent-tools/backups" / datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")


def write_if_changed(path, content):
    data = content.encode("utf-8")
    if path.exists() and path.read_bytes() == data:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        target = BACKUP / path.relative_to(PROFILE)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)
    temporary = path.with_name(path.name + ".agent-tools-new")
    temporary.write_bytes(data)
    temporary.replace(path)
    print("updated:", path)


def list_hooks(codex):
    proc = subprocess.Popen([str(codex), "app-server"], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            text=True, encoding="utf-8", cwd=PROFILE)
    lines = queue.Queue()
    def reader():
        for line in proc.stdout:
            lines.put(line)
    threading.Thread(target=reader, daemon=True).start()
    def send(payload):
        proc.stdin.write(json.dumps(payload) + "\n")
        proc.stdin.flush()
    try:
        send({"id": 1, "method": "initialize", "params": {
            "clientInfo": {"name": "windows-agent-tools", "version": "1"},
            "capabilities": {"experimentalApi": True}}})
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            try:
                response = json.loads(lines.get(timeout=1))
            except queue.Empty:
                if proc.poll() is not None:
                    raise RuntimeError("Codex app-server exited before listing hooks")
                continue
            if response.get("id") == 1:
                if "error" in response:
                    raise RuntimeError("Codex initialization failed")
                send({"method": "initialized"})
                send({"id": 2, "method": "hooks/list", "params": {}})
            elif response.get("id") == 2:
                if "error" in response:
                    raise RuntimeError("Codex hooks/list failed")
                return [hook for group in response["result"]["data"] for hook in group["hooks"]]
        raise RuntimeError("Codex hooks/list timed out")
    finally:
        proc.terminate()
        proc.wait(timeout=10)


def merge_guards(groups, adapter, commands, windows):
    kept = []
    for group in groups:
        hooks = group.get("hooks", [])
        remaining = [hook for hook in hooks if not (
            adapter.casefold() in hook.get("command", "").replace("\\", "/").casefold()
            and re.search(r"\s(?:secret|pr)\s*$", hook.get("command", "")))]
        if len(remaining) == len(hooks):
            kept.append(group)
        elif remaining:
            kept.append(dict(group, hooks=remaining))
    groups = kept
    for policy, matcher in (("secret", "Bash|Read|exec_command|shell_command|shell"),
                            ("pr", "Bash|exec_command|shell_command|shell")):
        command = commands[policy]
        if not any(h.get("command") == command for g in groups for h in g.get("hooks", [])):
            hook = {"type": "command", "command": command, "timeout": 10}
            if windows:
                hook["commandWindows"] = "& " + command
            groups.append({"matcher": matcher, "hooks": [hook]})
    return groups


def main():
    if os.name != "nt":
        raise RuntimeError("This installer is for Windows")
    python = Path(sys.executable).resolve()
    bash = Path(os.environ.get("ProgramFiles", "C:/Program Files")) / "Git/bin/bash.exe"
    if not bash.exists() or not shutil.which("jq"):
        raise RuntimeError("Install Git for Windows and jq before running this installer")
    skills = PROFILE / "skills"
    if not (skills / "review-handoff/SKILL.md").is_file():
        raise RuntimeError("Clone the private skills canon at ~/skills first")
    codex_cmd = shutil.which("codex.cmd")
    if not codex_cmd:
        raise RuntimeError("Codex npm command is missing")
    codex = Path(codex_cmd).parent / "node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
    if not codex.exists():
        raise RuntimeError("Cannot locate the installed Codex native executable")

    for agent in (".claude", ".codex"):
        destination = PROFILE / agent / "skills"
        destination.mkdir(parents=True, exist_ok=True)
        for source in sorted(skills.iterdir()):
            if not (source / "SKILL.md").is_file():
                continue
            link = destination / source.name
            if os.path.lexists(link):
                if link.resolve() != source.resolve():
                    raise RuntimeError(f"Preserving conflicting skill location: {link}")
            else:
                subprocess.run(["cmd.exe", "/d", "/c", "mklink", "/J", str(link), str(source)],
                               check=True, capture_output=True)
                print("linked:", link)

    # The canonical helper is unchanged; Python is explicit to avoid Store aliases.
    helper = ROOT / "macos/scripts/agent-pr"
    write_if_changed(BIN / "agent-pr.cmd", f'@echo off\r\n"{python}" -X utf8 "{helper}" %*\r\nexit /b %errorlevel%\r\n')
    write_if_changed(BIN / "agent-pr.ps1", f"& '{python}' -X utf8 '{helper}' @args\nexit $LASTEXITCODE\n")
    write_if_changed(BIN / "agent-pr", f"#!/bin/sh\nexec '{python.as_posix()}' -X utf8 '{helper.as_posix()}' \"$@\"\n")

    # Absolute paths avoid dependency on the launching Emacs process's old PATH.
    adapter = ROOT / "windows/scripts/agent-guard.py"
    commands = {name: f'"{python.as_posix()}" -X utf8 "{adapter.as_posix()}" {name}' for name in ("secret", "pr")}
    for relative in (".claude/settings.json", ".codex/hooks.json"):
        config_path = PROFILE / relative
        config = json.loads(config_path.read_text(encoding="utf-8-sig")) if config_path.exists() else {}
        groups = config.setdefault("hooks", {}).setdefault("PreToolUse", [])
        config["hooks"]["PreToolUse"] = merge_guards(groups, adapter.as_posix(), commands, relative == ".codex/hooks.json")
        write_if_changed(config_path, json.dumps(config, indent=2, ensure_ascii=False) + "\n")

    # Follow the existing Mac installer: trust only our exact listed commands.
    windows_commands = {"& " + command for command in commands.values()}
    guards = [h for h in list_hooks(codex) if h.get("source") == "user" and h.get("command") in windows_commands]
    if len(guards) != 2:
        raise RuntimeError("Codex did not discover both guards; trust was not written")
    config_path = PROFILE / ".codex/config.toml"
    config_text = config_path.read_text(encoding="utf-8") if config_path.exists() else ""
    for hook in guards:
        key = hook["key"]
        block = f'[hooks.state.{json.dumps(key)}]\ntrusted_hash = {json.dumps(hook["currentHash"])}\nenabled = true\n'
        pattern = re.compile(r'^\[hooks\.state\.' + re.escape(json.dumps(key)) + r'\]\r?\n(?:(?!\[).*(?:\n|$))*', re.M)
        if pattern.search(config_text):
            config_text = pattern.sub(lambda _: block + "\n", config_text, count=1)
        else:
            config_text = config_text.rstrip() + "\n\n" + block
    config_text = config_text.rstrip() + "\n"
    tomllib.loads(config_text)
    write_if_changed(config_path, config_text)
    verified = [h for h in list_hooks(codex) if h.get("command") in windows_commands]
    for hook in verified:
        print("Codex guard:", hook["command"].rsplit(" ", 1)[-1], "trust=", hook.get("trustStatus"), "enabled=", hook.get("enabled"))
    if len(verified) != 2 or any(h.get("trustStatus") != "trusted" or not h.get("enabled") for h in verified):
        raise RuntimeError("Codex guard trust verification failed")

    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment", 0, winreg.KEY_READ | winreg.KEY_SET_VALUE) as key:
        try:
            value, kind = winreg.QueryValueEx(key, "Path")
        except FileNotFoundError:
            value, kind = "", winreg.REG_EXPAND_SZ
        parts = value.split(";")
        if str(BIN).casefold() not in [os.path.expandvars(p).rstrip("/\\").casefold() for p in parts]:
            BACKUP.mkdir(parents=True, exist_ok=True)
            (BACKUP / "user-path.json").write_text(json.dumps({"value": value, "kind": kind}), encoding="utf-8")
            winreg.SetValueEx(key, "Path", 0, kind, value.rstrip(";") + ";" + str(BIN))
            result = ctypes.c_size_t()
            ctypes.windll.user32.SendMessageTimeoutW(0xffff, 0x001A, 0, "Environment", 2, 2000, ctypes.byref(result))
            print("added agent tools to user PATH")
    print("Installation verified. Backups, when needed:", BACKUP)


if __name__ == "__main__":
    main()
