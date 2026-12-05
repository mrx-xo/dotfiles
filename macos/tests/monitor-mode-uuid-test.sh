#!/bin/bash
# monitor-mode.sh uuid NAME...: prints display UUIDs, changes nothing.
# Expected values are read out of the script itself, never written here.

set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO_ROOT/macos/scripts/monitor-mode.sh"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
CALLS="$TMP/calls"
: > "$CALLS"

# Stubs: record every call; any `set` fails loudly and is flagged.
# betterdisplaycli answers `get --identifiers` with LUPA's serial under
# $STUB_LUPA_UUID when that is set, and acts missing under $STUB_BD_MISSING.
for tool in betterdisplaycli displayplacer; do
    cat > "$TMP/bin/$tool" <<STUB
#!/bin/bash
echo "$tool \$*" >> "$CALLS"
if [ "$tool" = betterdisplaycli ]; then
    [ -z "\${STUB_BD_MISSING:-}" ] || { echo "betterdisplaycli: command not found" >&2; exit 127; }
    if [ "\$1" = get ] && [ -n "\${STUB_LUPA_UUID:-}" ]; then
        printf '    "UUID" : "%s",\n    "alphanumericSerial" : "%s",\n' "\$STUB_LUPA_UUID" "\$STUB_LUPA_SERIAL"
        exit 0
    fi
fi
for a in "\$@"; do
    if [ "\$a" = set ]; then echo "$tool: unexpected set" >&2; echo SET >> "$TMP/set-called"; exit 9; fi
done
exit 0
STUB
    chmod +x "$TMP/bin/$tool"
done
# osascript must never be reached (no notification for uuid).
cat > "$TMP/bin/osascript" <<STUB
#!/bin/bash
echo osascript >> "$TMP/set-called"
exit 0
STUB
chmod +x "$TMP/bin/osascript"

expect_romulus=$(sed -n 's/^ROMULUS="\([0-9A-F-]*\)".*/\1/p' "$SCRIPT" | head -1)
expect_remus=$(sed -n 's/^REMUS="\([0-9A-F-]*\)".*/\1/p' "$SCRIPT" | head -1)
expect_lupa_fallback=$(sed -n 's/^LUPA="\([0-9A-F-]*\)".*/\1/p' "$SCRIPT" | head -1)
export STUB_LUPA_SERIAL
STUB_LUPA_SERIAL=$(sed -n 's/^LUPA_SERIAL="\([^"]*\)".*/\1/p' "$SCRIPT" | head -1)

# The script keeps its state under $HOME; every run here uses a temporary
# HOME holding state from before the 2026-09 renames, which the script
# migrates on other commands.  uuid must leave it exactly as it was.
export HOME="$TMP/home"
mkdir -p "$HOME/.local/state/monitor-mode"
echo mac > "$HOME/.local/state/monitor-mode/center"
echo pc > "$HOME/.local/state/monitor-mode/remus"
snapshot() { (cd "$HOME" && find . | sort && find . -type f | sort | xargs cat); }
before=$(snapshot)

out=$(PATH="$TMP/bin:$PATH" "$SCRIPT" uuid romulus remus 2>"$TMP/err")
rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$expect_romulus"$'\n'"$expect_remus" ] && [ -n "$expect_romulus" ] && [ -n "$expect_remus" ]; then
    pass "uuid romulus remus prints both UUIDs in order"
else
    fail "uuid romulus remus prints both UUIDs in order (rc=$rc out=$out)"
fi

out=$(PATH="$TMP/bin:$PATH" "$SCRIPT" uuid remus romulus 2>/dev/null)
if [ "$out" = "$expect_remus"$'\n'"$expect_romulus" ]; then
    pass "uuid keeps the order it is given"
else
    fail "uuid keeps the order it is given"
fi

out=$(PATH="$TMP/bin:$PATH" "$SCRIPT" uuid nope 2>"$TMP/err")
rc=$?
if [ "$rc" = 1 ] && [ -z "$out" ] && grep -q 'unknown display' "$TMP/err"; then
    pass "uuid nope exits 1 with the unknown display message"
else
    fail "uuid nope exits 1 with the unknown display message (rc=$rc)"
fi

# LUPA is looked up by serial, so a replug into another port still answers.
out=$(PATH="$TMP/bin:$PATH" STUB_LUPA_UUID=ABCDEF01-2345-6789-ABCD-EF0123456789 "$SCRIPT" uuid lupa 2>/dev/null)
if [ "$out" = ABCDEF01-2345-6789-ABCD-EF0123456789 ] && [ -n "$STUB_LUPA_SERIAL" ]; then
    pass "uuid lupa prints the UUID matched by LUPA's serial"
else
    fail "uuid lupa prints the UUID matched by LUPA's serial (out=$out)"
fi

out=$(PATH="$TMP/bin:$PATH" STUB_BD_MISSING=1 "$SCRIPT" uuid lupa 2>/dev/null)
if [ "$out" = "$expect_lupa_fallback" ] && [ -n "$expect_lupa_fallback" ]; then
    pass "uuid lupa without BetterDisplay prints the script's fallback"
else
    fail "uuid lupa without BetterDisplay prints the script's fallback (out=$out)"
fi

if [ "$(snapshot)" = "$before" ]; then
    pass "uuid created, renamed and rewrote nothing under HOME"
else
    fail "uuid created, renamed and rewrote nothing under HOME"
fi

empty="$TMP/empty-home"; mkdir "$empty"
HOME="$empty" PATH="$TMP/bin:$PATH" "$SCRIPT" uuid romulus >/dev/null 2>&1
if [ -z "$(find "$empty" -mindepth 1)" ]; then
    pass "uuid creates no state directory"
else
    fail "uuid creates no state directory"
fi

if [ ! -e "$TMP/set-called" ]; then
    pass "no set call and no notification happened"
else
    fail "no set call and no notification happened"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
