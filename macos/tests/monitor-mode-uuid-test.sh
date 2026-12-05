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
for tool in betterdisplaycli displayplacer; do
    cat > "$TMP/bin/$tool" <<STUB
#!/bin/bash
echo "$tool \$*" >> "$CALLS"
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

if [ ! -e "$TMP/set-called" ]; then
    pass "no set call and no notification happened"
else
    fail "no set call and no notification happened"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
