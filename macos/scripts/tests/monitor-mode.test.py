"""Exercise monitor handoff without touching physical displays or Windows."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "monitor-mode.sh"


class WindowsSyncTest(unittest.TestCase):
    def run_handoff(self, ssh_body):
        with tempfile.TemporaryDirectory() as root:
            home = Path(root)
            state = home / ".local/state/monitor-mode"
            state.mkdir(parents=True)
            (state / "romulus").write_text("pollux\n")
            (state / "remus").write_text("nemesis\n")
            bindir = home / "bin"
            bindir.mkdir()
            for name, body in {
                "betterdisplaycli": "echo 4370",
                "displayplacer": 'echo "Persistent screen id: 0CDDE5CC-F566-4B56-85FD-48B8EA229946"',
                "osascript": "exit 0",
                "ssh": ssh_body,
            }.items():
                executable = bindir / name
                executable.write_text("#!/bin/bash\n" + body + "\n")
                executable.chmod(0o755)
            env = dict(os.environ, HOME=root,
                       PATH=str(bindir) + ":/usr/bin:/bin")
            result = subprocess.run(
                ["/bin/bash", str(SCRIPT), "remus", "nemesis"], env=env,
                capture_output=True, text=True, timeout=5)
            completed = (home / "ssh-completed").exists()
            # Let an incorrectly detached stub finish before removing its HOME.
            import time
            time.sleep(0.4)
            return result, completed

    def test_handoff_waits_for_windows_request(self):
        result, completed = self.run_handoff(
            'sleep 0.2\ntouch "$HOME/ssh-completed"')
        self.assertEqual(result.returncode, 0)
        self.assertTrue(completed, "handoff exited before Windows request finished")

    def test_failed_windows_request_is_visible(self):
        result, _ = self.run_handoff('echo "connection failed" >&2\nexit 255')
        self.assertIn("Windows sync failed", result.stdout + result.stderr)


class ClaimTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        self.state = self.home / ".local/state/monitor-mode"
        self.state.mkdir(parents=True)
        (self.state / "romulus").write_text("pollux\n")
        (self.state / "remus").write_text("nemesis\n")
        bindir = self.home / "bin"
        bindir.mkdir()
        for name, body in {
            "betterdisplaycli": "echo 4370",
            "displayplacer": 'echo "Persistent screen id: 0CDDE5CC-F566-4B56-85FD-48B8EA229946"',
            "osascript": "exit 0",
            "ssh": "exit 0",
            "yabai": "echo '[]'",
            "sleep": "exit 0",
        }.items():
            exe = bindir / name
            exe.write_text("#!/bin/bash\n" + body + "\n")
            exe.chmod(0o755)
        self.env = dict(os.environ, HOME=self.tmp.name, MONITOR_MODE_LOCK_TRIES="2",
                        PATH=str(bindir) + ":/usr/bin:/bin")

    def tearDown(self):
        self.tmp.cleanup()

    def run_mm(self, *args):
        return subprocess.run(["/bin/bash", str(SCRIPT), *args], env=self.env,
                              capture_output=True, text=True, timeout=20)

    def test_claim_switches_and_remembers_previous_machine(self):
        r = self.run_mm("claim", "remus", "pollux", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip().splitlines()[-1], "ok nemesis")
        self.assertEqual((self.state / "remus").read_text().strip(), "pollux")
        claim = (self.state / "claims/remus").read_text()
        self.assertIn("holder=pollux", claim)
        self.assertIn("restore=nemesis", claim)

    def test_second_holder_is_refused(self):
        self.run_mm("claim", "remus", "pollux", "pollux")
        r = self.run_mm("claim", "remus", "nemesis", "nemesis")
        self.assertEqual(r.returncode, 3)
        self.assertEqual(r.stdout.strip(), "busy pollux")
        self.assertEqual((self.state / "remus").read_text().strip(), "pollux")

    def test_release_restores_previous_machine(self):
        self.run_mm("claim", "remus", "pollux", "pollux")
        r = self.run_mm("release", "remus", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip().splitlines()[-1], "restored nemesis")
        self.assertEqual((self.state / "remus").read_text().strip(), "nemesis")
        self.assertFalse((self.state / "claims/remus").exists())

    def test_release_leaves_a_manual_change_alone(self):
        self.run_mm("claim", "remus", "pollux", "pollux")
        (self.state / "remus").write_text("work\n")
        r = self.run_mm("release", "remus", "pollux")
        self.assertEqual(r.stdout.strip().splitlines()[-1], "left work")
        self.assertEqual((self.state / "remus").read_text().strip(), "work")
        self.assertFalse((self.state / "claims/remus").exists())

    def test_release_by_wrong_holder_keeps_the_claim(self):
        self.run_mm("claim", "remus", "pollux", "pollux")
        r = self.run_mm("release", "remus", "nemesis")
        self.assertEqual(r.returncode, 3)
        self.assertTrue((self.state / "claims/remus").exists())

    def test_json_reports_machine_and_holder(self):
        self.run_mm("claim", "remus", "pollux", "pollux")
        r = self.run_mm("json")
        import json
        data = json.loads(r.stdout)
        self.assertEqual(data["remus"], {"machine": "pollux", "claimedBy": "pollux", "dark": False, "side": "right"})
        self.assertEqual(data["romulus"]["claimedBy"], "")

    def test_live_lock_makes_a_second_run_wait_then_fail(self):
        holder = subprocess.Popen(["sleep", "30"])
        try:
            lock = self.state / "lock.d"
            lock.mkdir()
            (lock / "pid").write_text(str(holder.pid))
            r = self.run_mm("remus", "pollux")
            self.assertEqual(r.returncode, 1)
            self.assertIn("busy", r.stderr)
            self.assertEqual((self.state / "remus").read_text().strip(), "nemesis")
        finally:
            holder.kill()
            holder.wait()

    def test_stale_lock_is_taken_over(self):
        lock = self.state / "lock.d"
        lock.mkdir()
        (lock / "pid").write_text("999999")
        r = self.run_mm("remus", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.state / "remus").read_text().strip(), "pollux")
        self.assertFalse(lock.exists(), "lock released on exit")


ROMULUS = "8C207E30-FF6D-4624-A998-F6D7962597F6"
REMUS = "0CDDE5CC-F566-4B56-85FD-48B8EA229946"
LUPA = "05184272-2EE1-4B51-9DF5-9F7E1B60D44B"
TIBER = "37D8832A-2D66-02CA-B9F7-8F30A301B230"

# A display dropped with --connected=off stops enumerating and its DDC reads
# fail, like the real BetterDisplay; $HOME/visible is the enumerated set.
FAKE_BETTERDISPLAY = r'''
echo "$*" >> "$HOME/bd.log"
uuid=$(printf '%s\n' "$@" | sed -n 's/^--uuid=//p')
case "$*" in
  *--identifiers*) [ -f "$HOME/identifiers" ] && cat "$HOME/identifiers"; exit 0 ;;
  *--connected=off*) grep -v "$uuid" "$HOME/visible" > "$HOME/visible.new"
                     mv "$HOME/visible.new" "$HOME/visible" ;;
  *--connected=on*)  echo "$uuid" >> "$HOME/visible" ;;
  set*--ddc*) [ -e "$HOME/fail-ddc" ] && exit 1
              value=$(printf '%s\n' "$@" | sed -n 's/^--value=//p')
              echo "$value" > "$HOME/input-$uuid" ;;
  get*) grep -q "$uuid" "$HOME/visible" || exit 1
        if [ -f "$HOME/input-$uuid" ]; then
          echo $((4352 + $(cat "$HOME/input-$uuid")))
        elif [ "$uuid" = 05184272-2EE1-4B51-9DF5-9F7E1B60D44B ]; then
          echo 4369
        else
          echo 4370
        fi ;;
esac
exit 0
'''


class FakeDesk(unittest.TestCase):
    """ROMULUS, REMUS and LUPA all on POLLUX, behind the fake BetterDisplay."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        self.state = self.home / ".local/state/monitor-mode"
        self.state.mkdir(parents=True)
        (self.state / "romulus").write_text("pollux\n")
        (self.state / "remus").write_text("pollux\n")
        self.show(ROMULUS, REMUS, LUPA)
        bindir = self.home / "bin"
        bindir.mkdir()
        for name, body in {
            "betterdisplaycli": FAKE_BETTERDISPLAY,
            "displayplacer": 'sed "s/^/Persistent screen id: /" "$HOME/visible"',
            "osascript": 'echo "$*" >> "$HOME/notifications.log"',
            "ssh": "exit 0",
            "sleep": "exit 0",
            # enumerated displays, so the restore wait sees a reconnect at once
            "yabai": 'cat "$HOME/visible"',
        }.items():
            exe = bindir / name
            exe.write_text("#!/bin/bash\n" + body + "\n")
            exe.chmod(0o755)
        # The suite's fake desk has the POLLUX cable in LUPA's HDMI1 (17).
        self.env = dict(os.environ, HOME=self.tmp.name, MONITOR_MODE_LOCK_TRIES="2",
                        LUPA_POLLUX_INPUT="17", LUPA_WORK_INPUT="18",
                        PATH=str(bindir) + ":/usr/bin:/bin")

    def tearDown(self):
        self.tmp.cleanup()

    def show(self, *uuids):
        (self.home / "visible").write_text("".join(u + "\n" for u in uuids))

    def visible(self):
        return set((self.home / "visible").read_text().split())

    def machine(self, display):
        return (self.state / display).read_text().strip()

    def run_mm(self, *args):
        return subprocess.run(["/bin/bash", str(SCRIPT), *args], env=self.env,
                              capture_output=True, text=True, timeout=20)


class SoloTest(FakeDesk):
    def test_solo_leaves_only_the_named_dell_on_pollux(self):
        r = self.run_mm("solo", "remus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {REMUS})
        self.assertEqual(self.machine("remus"), "pollux")
        self.assertEqual(self.machine("romulus"), "off")
        self.assertEqual(self.machine("lupa"), "off")

    def test_solo_pulls_the_named_dell_back_from_another_machine(self):
        (self.state / "remus").write_text("nemesis\n")
        self.show(ROMULUS, LUPA)
        r = self.run_mm("solo", "remus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {REMUS})
        self.assertEqual(self.machine("remus"), "pollux")

    def test_solo_leaves_a_dell_showing_another_machine_alone(self):
        (self.state / "romulus").write_text("nemesis\n")
        self.show(REMUS, LUPA)
        r = self.run_mm("solo", "remus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.visible(), {REMUS})

    def test_solo_off_brings_back_what_solo_dropped(self):
        self.run_mm("solo", "remus")
        r = self.run_mm("solo", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})
        self.assertEqual(self.machine("romulus"), "pollux")
        self.assertEqual(self.machine("lupa"), "pollux")

    def test_solo_off_leaves_a_dell_showing_another_machine_alone(self):
        (self.state / "romulus").write_text("nemesis\n")
        self.show(REMUS, LUPA)
        self.run_mm("solo", "remus")
        self.run_mm("solo", "off")
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.visible(), {REMUS, LUPA})

    def test_a_preset_brings_a_dropped_dell_back(self):
        self.run_mm("solo", "remus")
        r = self.run_mm("romulus", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(ROMULUS, self.visible())
        self.assertEqual(self.machine("romulus"), "pollux")

    def test_reset_brings_lupa_back(self):
        self.run_mm("solo", "remus")
        r = self.run_mm("reset")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})
        self.assertEqual(self.machine("lupa"), "pollux")

    def test_solo_without_a_display_is_refused(self):
        r = self.run_mm("solo")
        self.assertEqual(r.returncode, 1)
        self.assertIn("usage", r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})

    def test_json_reports_a_dropped_dell_as_off(self):
        self.run_mm("solo", "remus")
        import json
        data = json.loads(self.run_mm("json").stdout)
        self.assertEqual(data["romulus"]["machine"], "off")
        self.assertEqual(data["remus"]["machine"], "pollux")
        self.assertEqual(data["romulus"]["side"], "left")
        self.assertEqual(data["remus"]["side"], "right")
        self.assertNotIn("side", data["lupa"])
        self.assertIs(data["romulus"]["dark"], False)
        (self.state / "dark-remus").touch()
        data = json.loads(self.run_mm("json").stdout)
        self.assertIs(data["remus"]["dark"], True)
        (self.state / "facing").write_text("flipped\n")
        data = json.loads(self.run_mm("json").stdout)
        self.assertEqual(data["romulus"]["side"], "right")
        self.assertEqual(data["remus"]["side"], "left")
        self.assertNotIn("side", data["lupa"])


class LupaSerialTest(FakeDesk):
    def test_lupa_is_found_by_serial_after_a_replug(self):
        moved = "AAAAAAAA-0000-0000-0000-000000000001"
        (self.home / "identifiers").write_text(
            '{\n  "UUID" : "%s",\n  "alphanumericSerial" : "4977H34",\n},{\n'
            '  "UUID" : "%s",\n  "alphanumericSerial" : "C3GZBY2",\n}\n' % (moved, ROMULUS))
        self.show(ROMULUS, REMUS, moved)
        (self.home / ("input-" + moved)).write_text("17\n")
        r = self.run_mm("solo", "remus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {REMUS})


class LupaSocketTest(FakeDesk):
    def test_the_cable_sockets_can_be_swapped(self):
        self.env.update(LUPA_POLLUX_INPUT="18", LUPA_WORK_INPUT="17")
        (self.home / f"input-{LUPA}").write_text("17\n")   # showing the work laptop
        r = self.run_mm("lupa", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.home / f"input-{LUPA}").read_text().strip(), "18")


class TiberTest(FakeDesk):
    """The built-in goes dark only under solo, and never strands POLLUX."""

    def setUp(self):
        super().setUp()
        self.show(ROMULUS, REMUS, LUPA, TIBER)

    def test_solo_drops_the_built_in_too(self):
        r = self.run_mm("solo", "remus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {REMUS})
        self.assertEqual(self.machine("tiber"), "off")

    def test_solo_off_brings_the_built_in_back(self):
        self.run_mm("solo", "remus")
        self.run_mm("solo", "off")
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA, TIBER})
        self.assertFalse((self.state / "tiber").exists())

    def test_reset_brings_the_built_in_back(self):
        self.run_mm("solo", "remus")
        self.run_mm("reset")
        self.assertIn(TIBER, self.visible())

    def test_sending_the_kept_dell_away_brings_the_built_in_back(self):
        self.run_mm("solo", "remus")
        r = self.run_mm("remus", "nemesis")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(TIBER, self.visible())

    def test_built_in_stays_when_the_kept_dell_fails(self):
        (self.state / "remus").write_text("nemesis\n")
        self.show(ROMULUS, LUPA, TIBER)
        (self.home / "fail-ddc").touch()
        r = self.run_mm("solo", "remus")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(TIBER, self.visible())

    def test_check_rescues_when_the_kept_dell_vanishes(self):
        self.run_mm("solo", "remus")
        self.show()  # the dock dropped: nothing enumerated at all
        r = self.run_mm("check")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(TIBER, self.visible())
        self.assertIn(ROMULUS, self.visible())
        self.assertFalse((self.state / "tiber").exists())

    def test_check_leaves_a_healthy_solo_alone(self):
        self.run_mm("solo", "remus")
        self.run_mm("check")
        self.assertEqual(self.visible(), {REMUS})

    def test_check_does_nothing_when_the_display_list_cannot_be_read(self):
        self.run_mm("solo", "remus")
        exe = self.home / "bin/displayplacer"
        exe.write_text("#!/bin/bash\nexit 1\n")
        self.run_mm("check")
        self.assertEqual(self.visible(), {REMUS})
        self.assertEqual(self.machine("tiber"), "off")

    def test_a_failed_reconnect_keeps_the_marker(self):
        self.run_mm("solo", "remus")
        exe = self.home / "bin/betterdisplaycli"
        exe.write_text("#!/bin/bash\nexit 1\n")
        self.run_mm("solo", "off")
        self.assertEqual(self.machine("tiber"), "off")

    def test_a_closed_lid_is_not_reopened(self):
        self.show(ROMULUS, REMUS, LUPA)  # built-in absent, not dropped by us
        self.run_mm("solo", "remus")
        self.run_mm("solo", "off")
        self.assertNotIn(TIBER, self.visible())


class KillTest(FakeDesk):
    def test_kill_drops_just_that_display(self):
        r = self.run_mm("kill", "lupa")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS})
        self.assertEqual(self.machine("lupa"), "off")
        self.assertEqual(self.machine("romulus"), "pollux")

    def test_kill_again_brings_lupa_back(self):
        self.run_mm("kill", "lupa")
        r = self.run_mm("kill", "lupa")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})
        self.assertEqual(self.machine("lupa"), "pollux")

    def test_kill_again_brings_a_dell_back(self):
        self.run_mm("kill", "romulus")
        self.assertEqual(self.visible(), {REMUS, LUPA})
        self.assertEqual(self.machine("romulus"), "off")
        r = self.run_mm("kill", "romulus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})
        self.assertEqual(self.machine("romulus"), "pollux")

    def test_kill_refuses_a_dell_showing_another_machine(self):
        (self.state / "remus").write_text("nemesis\n")
        self.show(ROMULUS, LUPA)
        r = self.run_mm("kill", "remus")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(self.machine("remus"), "nemesis")
        self.assertEqual(self.visible(), {ROMULUS, LUPA})

    def test_kill_refuses_the_last_display(self):
        self.show(REMUS)
        r = self.run_mm("kill", "remus")
        self.assertEqual(r.returncode, 1)
        self.assertIn("last display", r.stderr)
        self.assertEqual(self.visible(), {REMUS})
        self.assertEqual(self.machine("remus"), "pollux")

    def test_kill_without_a_display_is_refused(self):
        r = self.run_mm("kill")
        self.assertEqual(r.returncode, 1)
        self.assertIn("usage", r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})


class KomaxDesk(FakeDesk):
    """FakeDesk plus logging stubs for the KOMAX grammar (arm / fire / nyx)."""

    def setUp(self):
        super().setUp()
        bindir = self.home / "bin"
        for name, body in {
            "sketchybar": 'echo "sketchybar $*" >> "$HOME/calls.log"',
            "osascript": 'echo "osascript $*" >> "$HOME/calls.log"',
            "ssh": 'echo "ssh $*" >> "$HOME/calls.log"',
        }.items():
            exe = bindir / name
            exe.write_text("#!/bin/bash\n" + body + "\n")
            exe.chmod(0o755)
        # FakeDesk stubs sleep for speed; the arm expiry needs the real one.
        (bindir / "sleep").unlink(missing_ok=True)
        self.env["MONITOR_MODE_ARM_SECONDS"] = "1"
        sidecar = bindir / "sidecar"
        sidecar.write_text(
            "#!/bin/bash\n"
            'echo "$1" >> "$HOME/sidecar.log"\n'
            '[ -e "$HOME/sidecar-fails" ] && { echo "Sidecar \\"quoted\\" failed"; exit 1; }\n'
            '[ "$1" = connect ] && [ -e "$HOME/connect-fails-once" ] && { rm "$HOME/connect-fails-once"; echo "SidecarErrorDeviceTimedOut"; exit 1; }\n'
            '[ "$1" = status ] && echo "iPad connected; auto-connect on; last result: idle; hold off"\n'
            "exit 0\n")
        sidecar.chmod(0o755)
        self.env["SIDECAR_BIN"] = str(sidecar)

    def sidecar_calls(self):
        log = self.home / "sidecar.log"
        return log.read_text().split() if log.exists() else []

    def calls(self):
        log = self.home / "calls.log"
        return log.read_text() if log.exists() else ""

    def armed(self):
        return self.run_mm("armed").stdout


class ArmTest(KomaxDesk):
    def test_arm_adds_and_press_again_removes(self):
        self.assertEqual(self.run_mm("arm", "romulus").returncode, 0)
        self.assertEqual(self.armed(), "romulus\n")
        self.run_mm("arm", "remus")
        self.assertEqual(self.armed(), "romulus\nremus\n")
        self.run_mm("arm", "romulus")
        self.assertEqual(self.armed(), "remus\n")

    def test_armed_is_fleet_ordered_regardless_of_press_order(self):
        for s in ("nyx", "remus", "romulus"):
            self.run_mm("arm", s)
        self.assertEqual(self.armed(), "romulus\nremus\nnyx\n")

    def test_arm_expires(self):
        self.run_mm("arm", "romulus")
        time.sleep(1.6)
        self.assertEqual(self.armed(), "")

    def test_press_restarts_expiry(self):
        self.run_mm("arm", "romulus")
        time.sleep(0.7)
        self.run_mm("arm", "remus")
        time.sleep(0.7)
        self.assertEqual(self.armed(), "romulus\nremus\n")

    def test_arm_rejects_unknown_screen(self):
        self.assertNotEqual(self.run_mm("arm", "lupa").returncode, 0)
        self.assertEqual(self.armed(), "")

    def test_arm_renders_indicator(self):
        self.run_mm("arm", "nyx")
        self.assertIn("sketchybar --set komax_armed label=NYX drawing=on", self.calls())
        self.run_mm("arm", "nyx")
        self.assertIn("drawing=off", self.calls())


class FireTest(KomaxDesk):
    def test_empty_set_pollux_or_nemesis_moves_both_dells_only(self):
        r = self.run_mm("fire", "nemesis")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.machine("remus"), "nemesis")
        self.assertFalse((self.state / "lupa").exists(), "LUPA untouched")

    def test_empty_set_work_does_nothing_and_notifies(self):
        r = self.run_mm("fire", "work")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("remus"), "pollux")
        self.assertIn("nothing armed", self.calls())

    def test_only_armed_screens_move(self):
        self.run_mm("arm", "romulus")
        self.run_mm("fire", "nemesis")
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.machine("remus"), "pollux")

    def test_fire_clears_the_armed_set_and_indicator(self):
        self.run_mm("arm", "romulus")
        self.run_mm("fire", "pollux")
        self.assertEqual(self.armed(), "")
        self.assertIn("drawing=off", self.calls())

    def test_remus_to_work_takes_lupa_and_back(self):
        self.run_mm("arm", "remus"); self.run_mm("fire", "work")
        self.assertEqual(self.machine("remus"), "work")
        self.assertEqual(self.machine("lupa"), "work")
        self.run_mm("arm", "remus"); self.run_mm("fire", "pollux")
        self.assertEqual(self.machine("remus"), "pollux")
        self.assertEqual(self.machine("lupa"), "pollux")

    def test_both_armed_dells_can_move_to_work(self):
        self.run_mm("arm", "romulus"); self.run_mm("arm", "remus")
        self.run_mm("fire", "work")
        self.assertEqual(self.machine("romulus"), "work")
        self.assertEqual(self.machine("remus"), "work")

    def test_romulus_work_only_moves_romulus(self):
        (self.state / "lupa").write_text("pollux\n")
        for args in (("romulus", "work"), ("fire", "work", "romulus")):
            with self.subTest(args=args):
                result = self.run_mm(*args)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.machine("romulus"), "work")
                self.assertEqual(self.machine("remus"), "pollux")
                self.assertEqual(self.machine("lupa"), "pollux")
                self.assertNotIn(ROMULUS, self.visible())
                self.run_mm("romulus", "pollux")
                self.assertIn(ROMULUS, self.visible())

    def test_fire_syncs_windows_once(self):
        self.run_mm("arm", "romulus"); self.run_mm("arm", "remus")
        self.run_mm("fire", "nemesis")
        self.assertEqual(self.calls().count("ssh "), 1)

    def test_fire_waits_for_the_lock(self):
        holder = subprocess.Popen(["sleep", "30"])
        try:
            lock = self.state / "lock.d"
            lock.mkdir()
            (lock / "pid").write_text(str(holder.pid))
            r = self.run_mm("fire", "nemesis")
            self.assertEqual(r.returncode, 1)
            self.assertIn("busy", r.stderr)
            self.assertEqual(self.machine("romulus"), "pollux")
        finally:
            holder.kill()

    def fire_behind_lock(self, machine, during):
        """Hold the lock, start fire (it waits), run `during`, release, wait for fire."""
        import shutil
        holder = subprocess.Popen(["sleep", "30"])
        lock = self.state / "lock.d"
        lock.mkdir()
        (lock / "pid").write_text(str(holder.pid))
        env = dict(self.env, MONITOR_MODE_LOCK_TRIES="40")
        fire = subprocess.Popen(["/bin/bash", str(SCRIPT), "fire", machine], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True)
        try:
            time.sleep(0.5)
            during()
        finally:
            holder.kill()
            shutil.rmtree(lock, ignore_errors=True)
        out, err = fire.communicate(timeout=30)
        return fire.returncode, out + err

    def test_arm_during_fire_is_not_consumed(self):
        self.run_mm("arm", "remus")
        rc, _ = self.fire_behind_lock("nemesis", lambda: self.run_mm("arm", "romulus"))
        self.assertEqual(rc, 0)
        self.assertEqual(self.machine("remus"), "nemesis")
        self.assertEqual(self.machine("romulus"), "pollux", "pressed while fire waited: must survive for the next fire")
        self.assertEqual(self.armed(), "romulus\n")

    def test_set_snapshotted_before_waiting_so_expiry_cannot_widen_a_fire(self):
        self.run_mm("arm", "romulus")
        rc, _ = self.fire_behind_lock("nemesis", lambda: time.sleep(1.6))
        self.assertEqual(rc, 0)
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.machine("remus"), "pollux", "expired-while-waiting must not become 'both Dells'")

    def test_fire_with_explicit_screens_ignores_the_armed_set(self):
        self.run_mm("arm", "remus")
        r = self.run_mm("fire", "nemesis", "romulus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.machine("remus"), "pollux")

    def test_disarm_clears_the_set_and_indicator(self):
        self.run_mm("arm", "romulus")
        self.run_mm("disarm")
        self.assertEqual(self.armed(), "")
        self.assertIn("drawing=off", self.calls())


class NyxTest(KomaxDesk):
    def test_nyx_nemesis_requests_native_remote(self):
        r = self.run_mm("nyx", "nemesis")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.sidecar_calls(), ["remote"])

    def test_nyx_pollux_releases_then_connects(self):
        self.run_mm("nyx", "pollux")
        self.assertEqual(self.sidecar_calls(), ["release", "connect"])

    def test_nyx_pollux_retries_connect_once_after_a_timeout(self):
        (self.home / "connect-fails-once").touch()
        r = self.run_mm("nyx", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.sidecar_calls(), ["release", "connect", "connect"])

    def test_nyx_work_is_refused(self):
        self.assertNotEqual(self.run_mm("nyx", "work").returncode, 0)
        self.assertEqual(self.sidecar_calls(), [])

    def test_fire_with_only_nyx_touches_no_dell_and_no_ssh(self):
        self.run_mm("arm", "nyx"); self.run_mm("fire", "nemesis")
        self.assertEqual(self.machine("romulus"), "pollux")
        self.assertEqual(self.machine("remus"), "pollux")
        self.assertNotIn("ssh ", self.calls())
        self.assertEqual(self.sidecar_calls(), ["remote"])

    def test_fire_with_dell_and_nyx_does_both(self):
        self.run_mm("arm", "romulus"); self.run_mm("arm", "nyx"); self.run_mm("fire", "nemesis")
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertEqual(self.sidecar_calls(), ["remote"])

    def test_fire_nyx_to_work_is_ignored(self):
        self.run_mm("arm", "nyx"); self.run_mm("fire", "work")
        self.assertEqual(self.sidecar_calls(), [])

    def test_nyx_failure_does_not_block_dells(self):
        (self.home / "sidecar-fails").touch()
        self.run_mm("arm", "nyx"); self.run_mm("arm", "romulus")
        r = self.run_mm("fire", "nemesis")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.machine("romulus"), "nemesis")
        self.assertIn("NYX", self.calls())

    def test_nyx_failure_text_is_safe_for_osascript(self):
        (self.home / "sidecar-fails").touch()
        self.run_mm("nyx", "nemesis")
        self.assertIn("NYX: Sidecar quoted failed", self.calls())

    def test_json_shape_is_unchanged(self):
        keys = set(json.loads(self.run_mm("json").stdout).keys())
        self.assertTrue(keys <= {"romulus", "remus", "lupa"}, keys)
        self.assertNotIn("nyx", keys)
        self.assertNotIn("armed", keys)

    def test_status_reports_nyx(self):
        out = self.run_mm("status").stdout
        self.assertIn("nyx:", out)
        self.assertIn("pollux", out.split("nyx:")[1])
        self.assertIn("(hold off)", out.split("nyx:")[1])


class LupaSwitchTest(FakeDesk):
    def setUp(self):
        super().setUp()
        (self.state / "lupa").write_text("pollux\n")

    def test_work_switches_to_hdmi2_before_disconnecting(self):
        r = self.run_mm("lupa", "work")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("lupa"), "work")
        self.assertEqual(self.visible(), {ROMULUS, REMUS})
        calls = (self.home / "bd.log").read_text().splitlines()
        switch = f"set --uuid={LUPA} --ddc --vcp=inputSelect --value=18"
        disconnect = f"set --uuid={LUPA} --connected=off"
        self.assertLess(calls.index(switch), calls.index(disconnect))

    def test_pollux_reconnects_before_selecting_hdmi1(self):
        (self.state / "lupa").write_text("work\n")
        self.show(ROMULUS, REMUS)
        r = self.run_mm("lupa", "pollux")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("lupa"), "pollux")
        self.assertIn(LUPA, self.visible())
        calls = (self.home / "bd.log").read_text().splitlines()
        connect = f"set --uuid={LUPA} --connected=on"
        switch = f"set --uuid={LUPA} --ddc --vcp=inputSelect --value=17"
        self.assertLess(calls.index(connect), calls.index(switch))

    def test_work_presets_include_lupa(self):
        for args in [("work",), ("pollux", "work")]:
            with self.subTest(args=args):
                r = self.run_mm(*args)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.machine("lupa"), "work")
                self.assertEqual(self.machine("remus"), "work")
                self.assertEqual(self.visible(), {ROMULUS})

    def test_mac_presets_return_lupa_from_work(self):
        for args in [("mac",), ("pollux",)]:
            with self.subTest(args=args):
                (self.state / "lupa").write_text("work\n")
                self.show(ROMULUS, REMUS)
                r = self.run_mm(*args)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.machine("lupa"), "pollux")
                self.assertIn(LUPA, self.visible())
                self.assertIn(f"set --uuid={LUPA} --ddc --vcp=inputSelect --value=17",
                              (self.home / "bd.log").read_text())

    def test_reset_forces_mac_input_despite_stale_pollux_state(self):
        (self.state / "lupa").write_text("pollux\n")
        (self.home / f"input-{LUPA}").write_text("18\n")
        r = self.run_mm("reset")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.home / f"input-{LUPA}").read_text().strip(), "17")

    def test_status_and_json_read_lupa_input_with_its_own_mapping(self):
        import json
        for value, machine in [(17, "pollux"), (18, "work")]:
            with self.subTest(machine=machine):
                (self.home / f"input-{LUPA}").write_text(str(value))
                r = self.run_mm("status")
                line = next(line for line in r.stdout.splitlines() if line.startswith("lupa:"))
                self.assertEqual(line.split()[1], machine)
                data = json.loads(self.run_mm("json").stdout)
                self.assertIn("lupa", data)
                self.assertEqual(data["lupa"]["machine"], machine)

    def test_solo_and_solo_off_preserve_lupa_on_work(self):
        (self.state / "lupa").write_text("work\n")
        self.show(ROMULUS, REMUS)
        self.run_mm("solo", "remus")
        r = self.run_mm("solo", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("lupa"), "work")
        self.assertNotIn(LUPA, self.visible())

    def test_solo_off_clears_off_state_after_lupa_reenumerates(self):
        self.run_mm("solo", "remus")
        self.show(REMUS, LUPA)
        r = self.run_mm("solo", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.machine("lupa"), "pollux")
        self.assertIn(LUPA, self.visible())

    def test_check_warns_when_dropped_lupa_reenumerates_without_switching(self):
        (self.state / "lupa").write_text("off\n")
        r = self.run_mm("check")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue((self.home / "notifications.log").exists())
        self.assertIn("LUPA", (self.home / "notifications.log").read_text())
        self.assertEqual(self.machine("lupa"), "off")
        self.assertNotIn("set ", (self.home / "bd.log").read_text())

    def test_solo_does_not_drop_reenumerated_lupa_showing_work(self):
        (self.home / f"input-{LUPA}").write_text("18\n")
        r = self.run_mm("solo", "remus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(LUPA, self.visible())
        self.assertNotIn(f"set --uuid={LUPA} --connected=off",
                         (self.home / "bd.log").read_text())

    def test_kill_refuses_lupa_showing_work_even_if_reenumerated(self):
        (self.home / f"input-{LUPA}").write_text("18\n")
        r = self.run_mm("kill", "lupa")
        self.assertEqual(r.returncode, 1)
        self.assertIn("nothing to kill", r.stderr)
        self.assertIn(LUPA, self.visible())

    def test_nemesis_is_rejected_without_switching_lupa(self):
        r = self.run_mm("lupa", "nemesis")
        self.assertEqual(r.returncode, 1)
        self.assertIn("pollux|work", r.stderr)
        self.assertEqual(self.visible(), {ROMULUS, REMUS, LUPA})
        self.assertNotIn("set ", (self.home / "bd.log").read_text()
                         if (self.home / "bd.log").exists() else "")

    def test_failed_ddc_does_not_record_work_or_disconnect(self):
        (self.state / "lupa").write_text("pollux\n")
        (self.home / "fail-ddc").touch()
        r = self.run_mm("lupa", "work")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(self.machine("lupa"), "pollux")
        self.assertIn(LUPA, self.visible())


class LupaVoiceGateTest(FakeDesk):
    def test_voice_gate_allows_lupa_for_mac_and_work_only(self):
        scripts = self.home / ".dotfiles/macos/scripts"
        scripts.mkdir(parents=True)
        monitor = scripts / "monitor-mode.sh"
        monitor.write_text('#!/bin/bash\nprintf "%s\\n" "$*"\n')
        monitor.chmod(0o755)
        gate = SCRIPT.with_name("mon-voice-gate.sh")
        blackouts = ["blackout romulus", "blackout remus", "blackout lupa", "blackout off"]
        for command in ["lupa pollux", "lupa work", "lupa nemesis", "lupa work; id",
                        "blackout tiber", "json", *blackouts]:
            with self.subTest(command=command):
                env = dict(self.env, SSH_ORIGINAL_COMMAND=command)
                r = subprocess.run(["/bin/bash", str(gate)], env=env,
                                   capture_output=True, text=True, timeout=5)
                allowed = command in ["lupa pollux", "lupa work", "json", *blackouts]
                self.assertEqual(r.returncode, 0 if allowed else 1, r.stderr)
                if allowed:
                    self.assertEqual(r.stdout.strip(), command)




class BlackoutTest(FakeDesk):
    """blackout <screen>: Hammerspoon for a screen on POLLUX, a Windows task for NEMESIS."""

    def setUp(self):
        super().setUp()
        bindir = self.home / "bin"
        for name, body in {
            # hs-exit holds an exit status, hs-reply a canned reply; default tokens otherwise
            "hs": 'echo "hs $*" >> "$HOME/calls.log"\n'
                  '[ -e "$HOME/hs-reply" ] && cat "$HOME/hs-reply"\n'
                  '[ -e "$HOME/hs-exit" ] && exit $(cat "$HOME/hs-exit")\n'
                  '[ -e "$HOME/hs-reply" ] && exit 0\n'
                  'case "$*" in *clear*) echo cleared ;; *) echo covered ;; esac',
            # open writes $HOME/open-token where the URL handler would
            "open": 'echo "open $*" >> "$HOME/calls.log"\n[ -e "$HOME/open-fail" ] && exit 1\n'
                    '[ -e "$HOME/open-token" ] && cp "$HOME/open-token" "$HOME/.local/state/monitor-mode/blackout.result"\nexit 0',
            # ssh-fail = cannot connect (255); ssh-exit holds the remote command's status
            "ssh": 'echo "ssh $*" >> "$HOME/calls.log"\n[ -e "$HOME/ssh-fail" ] && exit 255\n'
                   '[ -e "$HOME/ssh-exit" ] && exit $(cat "$HOME/ssh-exit")\nexit 0',
        }.items():
            exe = bindir / name
            exe.write_text("#!/bin/bash\n" + body + "\n")
            exe.chmod(0o755)

    def calls(self):
        f = self.home / "calls.log"
        return f.read_text().splitlines() if f.exists() else []

    def on_nemesis(self, display):
        (self.state / display).write_text("nemesis\n")
        if display == "romulus":
            (self.home / f"input-{ROMULUS}").write_text("15\n")

    def test_a_screen_on_pollux_is_covered_through_hammerspoon_with_no_ssh(self):
        r = self.run_mm("blackout", "lupa")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertEqual(len(calls), 1, calls)
        self.assertTrue(calls[0].startswith("hs "), calls)
        self.assertIn(f'blackout.cover("{LUPA}")', calls[0])

    def test_a_screen_on_nemesis_runs_the_task_for_its_side_in_both_facings(self):
        self.on_nemesis("remus")
        for facing, task in (("normal", "right"), ("flipped", "left")):
            (self.state / "facing").write_text(facing + "\n")
            (self.home / "calls.log").unlink(missing_ok=True)
            r = self.run_mm("blackout", "remus")
            self.assertEqual(r.returncode, 0, r.stderr)
            calls = self.calls()
            self.assertEqual(len(calls), 1, calls)
            self.assertTrue(calls[0].startswith("ssh "), calls)
            self.assertIn("mon-movie-" + task, calls[0])
        self.on_nemesis("romulus")
        (self.state / "facing").write_text("flipped\n")
        (self.home / "calls.log").unlink()
        self.assertEqual(self.run_mm("blackout", "romulus").returncode, 0)
        self.assertIn("mon-movie-right", self.calls()[0])

    def test_a_screen_on_the_work_laptop_or_off_is_refused_and_nothing_is_called(self):
        (self.state / "remus").write_text("work\n")
        (self.state / "romulus").write_text("off\n")
        self.show(REMUS, LUPA)
        for screen in ("remus", "romulus"):
            r = self.run_mm("blackout", screen)
            self.assertEqual(r.returncode, 1)
            self.assertEqual(r.stderr.strip().splitlines()[-1],
                             f"refused: {screen} is not on POLLUX or NEMESIS")
        self.assertEqual(self.calls(), [])

    def test_off_clears_hammerspoon_and_runs_the_task_only_when_a_dell_is_on_nemesis(self):
        r = self.run_mm("blackout", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(len(self.calls()), 1, self.calls())
        self.assertIn("blackout.clear()", self.calls()[0])
        self.on_nemesis("remus")
        (self.home / "calls.log").unlink()
        self.assertEqual(self.run_mm("blackout", "off").returncode, 0)
        calls = self.calls()
        self.assertTrue(calls[0].startswith("hs "), calls)
        self.assertIn("mon-movie-off", calls[1])

    def test_off_still_succeeds_when_the_windows_task_cannot_be_reached(self):
        self.on_nemesis("remus")
        (self.home / "ssh-fail").touch()
        r = self.run_mm("blackout", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex((self.state / "blackout.log").read_text().splitlines()[-1],
                         r"^\S+ \S+ off nemesis-off unreachable$")

    def test_off_fails_when_the_pc_answers_and_the_task_does_not_run(self):
        self.on_nemesis("remus")
        (self.home / "ssh-exit").write_text("1")
        r = self.run_mm("blackout", "off")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stderr.strip().splitlines()[-1], "FAILED: NEMESIS overlay off did not run")
        calls = self.calls()
        self.assertIn("blackout.clear()", calls[0])
        self.assertIn("mon-movie-off", calls[1])

    def test_a_dell_that_is_dark_on_nemesis_is_refused_and_nothing_is_called(self):
        self.on_nemesis("remus")
        (self.state / "dark-remus").touch()
        r = self.run_mm("blackout", "remus")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stderr.strip().splitlines()[-1], "refused: remus is dark on NEMESIS")
        self.assertEqual(self.calls(), [])

    def reply(self, text, exit_code=None):
        (self.home / "hs-reply").write_text(text + "\n")
        if exit_code is not None:
            (self.home / "hs-exit").write_text(str(exit_code))

    def test_an_unreachable_port_falls_back_to_the_url_and_is_confirmed(self):
        (self.home / "hs-exit").write_text("69")
        (self.home / "open-token").write_text("covered\n")
        r = self.run_mm("blackout", "lupa")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"open -g hammerspoon://blackout?screen={LUPA}", self.calls()[-1])
        self.assertIn(" lupa url covered", (self.state / "blackout.log").read_text())

    def test_an_unconfirmed_url_fallback_fails(self):
        (self.home / "hs-exit").write_text("69")
        for broken in ("open-fail", None):          # open fails / open writes nothing
            if broken:
                (self.home / broken).touch()
            r = self.run_mm("blackout", "lupa")
            self.assertEqual(r.returncode, 1)
            self.assertEqual(r.stderr.strip().splitlines()[-1], "FAILED: Hammerspoon did not answer")

    def test_a_lua_error_does_not_fall_back_and_is_reported(self):
        self.reply("[string]:1: attempt to index a nil value (global 'blackout')", 65)
        r = self.run_mm("blackout", "lupa")
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAILED: Hammerspoon said: [string]:1: attempt to index", r.stderr)
        self.assertFalse([c for c in self.calls() if c.startswith("open ")])

    def test_a_reply_that_is_not_the_token_is_reported_and_logged_in_full(self):
        self.reply("true")
        r = self.run_mm("blackout", "lupa")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stderr.strip().splitlines()[-1], "FAILED: Hammerspoon said: true")
        self.assertIn("rc=0 true", (self.state / "blackout.log").read_text())

    def test_noscreen_says_the_screen_was_not_found(self):
        self.reply("noscreen")
        r = self.run_mm("blackout", "lupa")
        self.assertEqual(r.stderr.strip().splitlines()[-1], "FAILED: Hammerspoon could not find that screen")

    def test_a_cover_on_nemesis_whose_task_fails_exits_1(self):
        self.on_nemesis("remus")
        (self.home / "ssh-fail").touch()
        r = self.run_mm("blackout", "remus")
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAILED: NEMESIS overlay task did not run", r.stderr)

    def test_off_restores_nemesis_even_when_hammerspoon_fails_and_returns_its_result(self):
        self.on_nemesis("remus")
        self.reply("boom", 65)
        r = self.run_mm("blackout", "off")
        self.assertEqual(r.returncode, 1)
        self.assertTrue(any("mon-movie-off" in c for c in self.calls()), self.calls())

    def test_every_run_appends_a_line_naming_the_engine(self):
        self.on_nemesis("remus")
        self.run_mm("blackout", "lupa")
        self.run_mm("blackout", "remus")
        log = (self.state / "blackout.log").read_text().splitlines()
        self.assertRegex(log[0], r"^\S+ \S+ lupa hs covered$")
        self.assertRegex(log[-1], r"^\S+ \S+ remus nemesis-right rc=0$")

    def test_an_unknown_screen_is_a_usage_error(self):
        r = self.run_mm("blackout", "tiber")
        self.assertEqual(r.returncode, 1)
        self.assertIn("usage", r.stderr)
        self.assertEqual(self.calls(), [])


class MovieBlackoutTest(unittest.TestCase):
    def run_movie(self, *args, ssh_status=0):
        with tempfile.TemporaryDirectory() as root:
            home = Path(root)
            bindir = home / "bin"
            bindir.mkdir()
            for name in ("ssh", "betterdisplaycli", "displayplacer", "osascript", "yabai"):
                exe = bindir / name
                exe.write_text('#!/bin/bash\nprintf "%s %s\\n" "' + name + '" "$*" >> "$HOME/calls"\nexit ' + str(ssh_status if name == "ssh" else 0) + '\n')
                exe.chmod(0o755)
            env = dict(os.environ, HOME=root, PATH=str(bindir) + ":/usr/bin:/bin")
            result = subprocess.run(["/bin/bash", str(SCRIPT), "movie", *args], env=env,
                                    text=True, capture_output=True, timeout=8)
            calls = (home / "calls").read_text() if (home / "calls").exists() else ""
            return result, calls

    def test_movie_only_submits_the_matching_desktop_task(self):
        for action in ("toggle", "off"):
            result, calls = self.run_movie(action)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("schtasks /run /tn mon-movie-" + action, calls)
            self.assertEqual(len(calls.splitlines()), 1, calls)
            self.assertTrue(calls.startswith("ssh "), calls)

    def test_movie_launch_only_runs_fixed_request_and_propagates_failure(self):
        for status in (0, 255):
            result, calls = self.run_movie("launch", ssh_status=status)
            self.assertEqual(result.returncode, 0 if status == 0 else 1)
            self.assertEqual(len(calls.splitlines()), 1)
            self.assertIn('CasaPlayer/request.ps1', calls)
            self.assertIn("-Command '& (Join-Path $env:LOCALAPPDATA", calls)
            self.assertNotIn('schtasks /run', calls)

    def test_movie_rejects_unknown_or_extra_arguments_without_side_effects(self):
        for args in ((), ("on",), ("off", "extra"), ("toggle; id",)):
            result, calls = self.run_movie(*args)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(calls, "")

    def test_movie_reports_a_failed_windows_submission(self):
        result, calls = self.run_movie("off", ssh_status=255)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Movie blackout request failed", result.stderr)

if __name__ == "__main__":
    unittest.main()
