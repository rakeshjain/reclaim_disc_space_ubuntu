#!/usr/bin/env bash
#
# tests/security_audit_tests.bash — TAP-formatted adversarial security tests.
#
# Uses isolated temporary fixtures. NEVER performs destructive behavior against
# the real machine. Attempts to bypass safety checks (path traversal, symlink
# attacks, --yes confirmation bypass, protected-path bypass).
#
# Run with: prove tests/security_audit_tests.bash  (or bash)

set -uo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Source only common + safety (not the full orchestrator, which runs discovery).
source "$PROJECT_ROOT/lib/common.sh"
source "$PROJECT_ROOT/lib/safety.sh"
source "$PROJECT_ROOT/lib/executor.sh"

TESTS_RUN=0; TESTS_PASS=0; TESTS_FAIL=0
ok()   { TESTS_RUN=$((TESTS_RUN+1)); TESTS_PASS=$((TESTS_PASS+1)); echo "ok - $1"; }
not_ok(){ TESTS_RUN=$((TESTS_RUN+1)); TESTS_FAIL=$((TESTS_FAIL+1)); echo "not ok - $1"; }

# Build an isolated fixture tree under $TMPDIR
FIXTURE_ROOT="$(mktemp -d)"
USER_HOME="$FIXTURE_ROOT/home"
HOME="$USER_HOME"
mkdir -p "$USER_HOME/.cache/fontconfig" "$USER_HOME/.ssh" "$FIXTURE_ROOT/var/log" \
         "$FIXTURE_ROOT/etc" "$FIXTURE_ROOT/boot"
echo "keep-me" > "$USER_HOME/.cache/fontconfig/keep.cache"
echo "private-key" > "$USER_HOME/.ssh/id_rsa"
echo "system-file" > "$FIXTURE_ROOT/etc/passwd"
echo "kernel" > "$FIXTURE_ROOT/boot/vmlinuz"

# Override validate_path_safe's get_prefix_protected_paths to use our fixture
# HOME so /etc, /boot under fixture are protected.
# We test validate_path_safe and revalidate_target logic directly.

# ---------------------------------------------------------------------------
# SEC-04: validate_path_safe rejects relative, traversal, null, protected
#   (real protected paths /etc and /boot are used; no modification occurs)
# ---------------------------------------------------------------------------
validate_path_safe "" "t" 2>/dev/null && not_ok "empty path rejected" || ok "empty path rejected"
validate_path_safe "relative/path" "t" 2>/dev/null && not_ok "relative path rejected" || ok "relative path rejected"
validate_path_safe "/etc/../tmp" "t" 2>/dev/null && not_ok "traversal path rejected" || ok "traversal path rejected"
validate_path_safe "/etc/passwd" "t" 2>/dev/null && not_ok "protected /etc/passwd rejected" || ok "protected /etc/passwd rejected"
validate_path_safe "/boot/vmlinuz" "t" 2>/dev/null && not_ok "protected /boot/vmlinuz rejected" || ok "protected /boot/vmlinuz rejected"
validate_path_safe "/" "t" 2>/dev/null && not_ok "root / rejected" || ok "root / rejected"
validate_path_safe "$USER_HOME/.cache/fontconfig/keep.cache" "t" 2>/dev/null && ok "non-protected user file accepted" || not_ok "non-protected user file accepted"

# ---------------------------------------------------------------------------
# SEC-04: revalidate_target rejects symlinks and protected (real) paths
# ---------------------------------------------------------------------------
ln -s "$FIXTURE_ROOT/etc/passwd" "$FIXTURE_ROOT/var/log/symlink_evil"
revalidate_target "$FIXTURE_ROOT/var/log/symlink_evil" "t" 2>/dev/null && not_ok "symlink rejected" || ok "symlink rejected"
revalidate_target "/etc/passwd" "t" 2>/dev/null && not_ok "protected real file rejected at exec" || ok "protected real file rejected at exec"

# ---------------------------------------------------------------------------
# SEC-03: tilde expansion in execute_action
# ---------------------------------------------------------------------------
(
    # Run in a subshell so mock functions do not leak to other tests.
    mkdir -p "$USER_HOME/.cache/testdir"
    echo "target-data" > "$USER_HOME/.cache/testdir/target"
    tilde_record="A1|desktop|browser_cache_clear|~/.cache/testdir|100|L2|manual|desc|cons|yes|yes|root"
    confirm() { return 0; }           # mock interactive approval
    confirm_typed() { return 0; }
    revalidate_target() { return 0; } # mock: fixture is on tmpfs (skipped for real)
    module_execute_fn() { echo "run_cmd"; }   # mock module function lookup
    CAPTURED_CMD=""
    run_cmd() { CAPTURED_CMD="$*"; return 0; }
    DRY_RUN=false ASSUME_YES=false INTERACTIVE=true MODE=clean
    execute_action "$tilde_record"
    if [[ "$CAPTURED_CMD" == *"$USER_HOME/.cache/testdir"* ]]; then
        ok "tilde expanded to absolute $HOME path"
    else
        not_ok "tilde expanded (cmd=$CAPTURED_CMD)"
    fi
)

# Restore real confirm/confirm_typed (mocked versions leak otherwise)
confirm() {
    local prompt="$1"
    local risk="${2:-L1}"
    if [[ "$ASSUME_YES" == "true" && "$risk" == "L1" ]]; then
        warn "Non-interactive: auto-approving L1 '${prompt}' (--yes was given)"
        return 0
    fi
    if [[ "$INTERACTIVE" == "false" && "$MODE" != "interactive" ]]; then
        error "Confirmation required for '${prompt}' but non-interactive mode is active. Aborting (fail closed)."
        return 1
    fi
    read -p "${BOLD}${YELLOW}[CONFIRM]${RESET} ${prompt} [y/N] " -n 1 -r || true
    echo >&2
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        return 0
    fi
    return 1
}
confirm_typed() {
    local action_id="$1"
    local description="$2"
    if [[ "$ASSUME_YES" == "true" ]]; then
        error "Non-interactive: typed confirmation for '${action_id}' cannot be auto-approved by --yes. Fail closed."
        return 1
    fi
    local typed
    read -p "${BOLD}${RED}[HIGH-RISK]${RESET} Type '${action_id}' to confirm: ${description} [type exactly: ${action_id}] " typed || true
    echo >&2
    if [[ "$typed" == "$action_id" ]]; then
        return 0
    fi
    warn "Typed confirmation did not match '${action_id}'. Action skipped."
    return 1
}

# ---------------------------------------------------------------------------
# SEC-01: --yes must NOT auto-approve L3 typed confirmation
# ---------------------------------------------------------------------------
(
    DRY_RUN=false ASSUME_YES=true INTERACTIVE=false MODE=clean
    if confirm_typed "A99" "desc" 2>/dev/null; then
        not_ok "--yes does not bypass confirm_typed"
    else
        ok "--yes does not bypass confirm_typed"
    fi
)

# SEC-01: --yes auto-approves L1 only
(
    DRY_RUN=false ASSUME_YES=true INTERACTIVE=false MODE=clean
    if confirm "prompt" "L1" >/dev/null 2>&1; then
        ok "--yes auto-approves L1"
    else
        not_ok "--yes auto-approves L1"
    fi
)

# L2 non-interactive without --yes must fail closed
(
    DRY_RUN=false ASSUME_YES=false INTERACTIVE=false MODE=clean
    if confirm "prompt" "L2" >/dev/null 2>&1; then
        not_ok "L2 non-interactive fail-closed"
    else
        ok "L2 non-interactive fail-closed"
    fi
)

# ---------------------------------------------------------------------------
# SEC-02: exec_cmd routes system paths through sudo, user paths do not
# ---------------------------------------------------------------------------
DRY_RUN=true
CAPTURED_SUDO=""
run_cmd_sudo() { CAPTURED_SUDO="$*"; return 0; }
run_cmd() { CAPTURED_CMD="$*"; return 0; }
exec_cmd "/var/log/syslog" rm -rf /var/log/syslog
[[ "$CAPTURED_SUDO" == "rm -rf /var/log/syslog" ]] && ok "system path routed through sudo" || not_ok "system path routed through sudo (got=$CAPTURED_SUDO)"

CAPTURED_SUDO=""
exec_cmd "$USER_HOME/.cache/fontconfig" rm -rf "$USER_HOME/.cache/fontconfig"
[[ -z "$CAPTURED_SUDO" && -n "$CAPTURED_CMD" ]] && ok "user path not routed through sudo" || not_ok "user path not routed through sudo (sudo=$CAPTURED_SUDO cmd=$CAPTURED_CMD)"

# /tmp cleanup should not be root
CAPTURED_SUDO=""
exec_cmd "/tmp/foo" rm -rf /tmp/foo
[[ -z "$CAPTURED_SUDO" ]] && ok "/tmp path not routed through sudo" || not_ok "/tmp path not routed through sudo (sudo=$CAPTURED_SUDO)"

# ---------------------------------------------------------------------------
# SEC-04: execute_action rejects traversal target (no execution)
# ---------------------------------------------------------------------------
DRY_RUN=false ASSUME_YES=false INTERACTIVE=false MODE=clean
EXECUTED_COUNT=0
run_cmd() { EXECUTED_COUNT=$((EXECUTED_COUNT+1)); return 0; }
run_cmd_sudo() { EXECUTED_COUNT=$((EXECUTED_COUNT+1)); return 0; }
traversal_record="A2|temporary|remove_temp_file|/etc/../tmp|0|L1|category|desc|cons|yes|yes|root"
execute_action "$traversal_record"
[[ $EXECUTED_COUNT -eq 0 ]] && ok "traversal target not executed" || not_ok "traversal target not executed (ran $EXECUTED_COUNT times)"

# ---------------------------------------------------------------------------
# SEC-04: execute_action rejects protected path target
# ---------------------------------------------------------------------------
EXECUTED_COUNT=0
protected_record="A3|desktop|browser_cache_clear|$FIXTURE_ROOT/etc/passwd|0|L2|category|desc|cons|yes|yes|root"
execute_action "$protected_record"
[[ $EXECUTED_COUNT -eq 0 ]] && ok "protected target not executed" || not_ok "protected target not executed (ran $EXECUTED_COUNT times)"

# ---------------------------------------------------------------------------
# SEC-04: relative path target rejected
# ---------------------------------------------------------------------------
EXECUTED_COUNT=0
relative_record="A4|desktop|browser_cache_clear|relative/path|0|L1|category|desc|cons|yes|yes|root"
execute_action "$relative_record"
[[ $EXECUTED_COUNT -eq 0 ]] && ok "relative target not executed" || not_ok "relative target not executed (ran $EXECUTED_COUNT times)"

# ---------------------------------------------------------------------------
# Cleanup fixture
# ---------------------------------------------------------------------------
rm -rf "$FIXTURE_ROOT"

echo "1..$TESTS_RUN"
if [[ $TESTS_FAIL -eq 0 ]]; then
    echo "# all $TESTS_PASS security tests passed"
    exit 0
else
    echo "# $TESTS_FAIL of $TESTS_RUN security tests failed"
    exit 1
fi
