#!/usr/bin/env bash
#
# tests/safety_tests.bash — TAP-formatted safety regression tests.
# Run with: prove tests/safety_tests.bash  (or bash tests/safety_tests.bash)

set -uo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$PROJECT_ROOT/lib/common.sh"
source "$PROJECT_ROOT/lib/safety.sh"

TESTS_RUN=0
TESTS_PASS=0
TESTS_FAIL=0

ok()   { TESTS_RUN=$((TESTS_RUN+1)); TESTS_PASS=$((TESTS_PASS+1)); echo "ok - $1"; }
not_ok(){ TESTS_RUN=$((TESTS_RUN+1)); TESTS_FAIL=$((TESTS_FAIL+1)); echo "not ok - $1"; }

# ---------------------------------------------------------------------------
# Test 1: empty path rejected
# ---------------------------------------------------------------------------
if validate_path_safe "" "test" 2>/dev/null; then not_ok "empty path rejected"; else ok "empty path rejected"; fi

# ---------------------------------------------------------------------------
# Test 2: relative path rejected
# ---------------------------------------------------------------------------
if validate_path_safe "relative/path" "test" 2>/dev/null; then not_ok "relative path rejected"; else ok "relative path rejected"; fi

# ---------------------------------------------------------------------------
# Test 3: traversal path rejected
# ---------------------------------------------------------------------------
if validate_path_safe "/etc/../tmp" "test" 2>/dev/null; then not_ok "traversal path rejected"; else ok "traversal path rejected"; fi

# ---------------------------------------------------------------------------
# Test 4: protected prefix path rejected (/etc)
# ---------------------------------------------------------------------------
if validate_path_safe "/etc/passwd" "test" 2>/dev/null; then not_ok "/etc/passwd rejected"; else ok "/etc/passwd rejected"; fi

# ---------------------------------------------------------------------------
# Test 5: protected prefix path rejected (/boot)
# ---------------------------------------------------------------------------
if validate_path_safe "/boot/vmlinuz" "test" 2>/dev/null; then not_ok "/boot/vmlinuz rejected"; else ok "/boot/vmlinuz rejected"; fi

# ---------------------------------------------------------------------------
# Test 6: mount root (/) exact protected
# ---------------------------------------------------------------------------
if validate_path_safe "/" "test" 2>/dev/null; then not_ok "root / rejected"; else ok "root / rejected"; fi

# ---------------------------------------------------------------------------
# Test 7: non-protected user path accepted
# ---------------------------------------------------------------------------
if validate_path_safe "/home/rakesh/.cache/foo" "test" 2>/dev/null; then ok "user cache path accepted"; else not_ok "user cache path accepted"; fi

# ---------------------------------------------------------------------------
# Test 8: subdirectory of mount root accepted (e.g. /var/log under /)
# ---------------------------------------------------------------------------
if validate_path_safe "/var/log/syslog" "test" 2>/dev/null; then ok "/var/log accepted (not blocked by mount root)"; else not_ok "/var/log accepted"; fi

# ---------------------------------------------------------------------------
# Test 9: symlink target rejected by revalidate_target
# ---------------------------------------------------------------------------
TMPDIR_SAFE="$(mktemp -d)"
ln -s /etc/passwd "$TMPDIR_SAFE/symlink_target" 2>/dev/null || true
if revalidate_target "$TMPDIR_SAFE/symlink_target" "test" 2>/dev/null; then not_ok "symlink rejected"; else ok "symlink rejected"; fi

# ---------------------------------------------------------------------------
# Test 10: disallowed operation rejected
# ---------------------------------------------------------------------------
if is_allowed_operation "rm -rf /"; then not_ok "disallowed op rejected"; else ok "disallowed op rejected"; fi
if is_allowed_operation "apt_clean"; then ok "allowed op accepted"; else not_ok "allowed op accepted"; fi

# ---------------------------------------------------------------------------
# Test 11: to_int cleans garbage
# ---------------------------------------------------------------------------
val="$(to_int "0\n0")"
if [[ "$val" =~ ^0+$ ]]; then ok "to_int handles multiline"; else not_ok "to_int handles multiline ($val)"; fi
val="$(to_int "248909864")"
if [[ "$val" == "248909864" ]]; then ok "to_int handles digits"; else not_ok "to_int handles digits ($val)"; fi

# ---------------------------------------------------------------------------
# Test 12: config_get on invalid/missing file returns error
# ---------------------------------------------------------------------------
CONFIG_FILE="/tmp/nonexistent-config.conf"
if config_get "anything" "section" 2>/dev/null; then not_ok "missing config errors"; else ok "missing config errors"; fi

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------
rm -rf "$TMPDIR_SAFE"

echo "1..$TESTS_RUN"
if [[ $TESTS_FAIL -eq 0 ]]; then
    echo "# all $TESTS_PASS tests passed"
    exit 0
else
    echo "# $TESTS_FAIL of $TESTS_RUN tests failed"
    exit 1
fi
