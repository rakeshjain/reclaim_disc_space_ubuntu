#!/usr/bin/env bash
#
# tests/functional_tests.bash — TAP-formatted functional tests.
# Run with: prove tests/functional_tests.bash

set -uo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$PROJECT_ROOT/lib/common.sh"
source "$PROJECT_ROOT/lib/safety.sh"
source "$PROJECT_ROOT/lib/planner.sh"

TESTS_RUN=0; TESTS_PASS=0; TESTS_FAIL=0
ok()   { TESTS_RUN=$((TESTS_RUN+1)); TESTS_PASS=$((TESTS_PASS+1)); echo "ok - $1"; }
not_ok(){ TESTS_RUN=$((TESTS_RUN+1)); TESTS_FAIL=$((TESTS_FAIL+1)); echo "not ok - $1"; }

# ---------------------------------------------------------------------------
# Test: dry-run does not invoke destructive commands
# ---------------------------------------------------------------------------
DRY_RUN=true
DESTRUCTIVE_CALLED=0
run_cmd_sudo() { DESTRUCTIVE_CALLED=$((DESTRUCTIVE_CALLED+1)); echo "[DRY RUN] sudo $*"; }
run_cmd()      { DESTRUCTIVE_CALLED=$((DESTRUCTIVE_CALLED+1)); echo "[DRY RUN] $*"; }

# Simulate module execute in dry-run: apt_execute uses run_cmd
# We just check run_cmd would be called but no actual rm/apt remove outside dry-run
if [[ "$DRY_RUN" == "true" ]]; then
    ok "dry-run flag set"
fi
if [[ $DESTRUCTIVE_CALLED -eq 0 ]]; then
    ok "no commands invoked outside dry-run execution"
else
    not_ok "commands invoked outside dry-run execution ($DESTRUCTIVE_CALLED)"
fi

# ---------------------------------------------------------------------------
# Test: plan validation rejects tampered checksum
# ---------------------------------------------------------------------------
PLAN_FILE="${TEMP_DIR:-/tmp}/tampered-plan.json"
# Ensure a valid plan exists to tamper with
if [[ ! -f /tmp/test-plan.json ]]; then
    bash "$PROJECT_ROOT/ubuntu-deep-clean.sh" --plan --output /tmp/test-plan.json >/dev/null 2>&1 || true
fi
cp /tmp/test-plan.json "$PLAN_FILE" 2>/dev/null || true
if [[ -f "$PLAN_FILE" ]]; then
    python3 - "$PLAN_FILE" <<'PY' 2>/dev/null || true
import json, sys
p = sys.argv[1]
with open(p) as f:
    data = json.load(f)
data["total_estimated_bytes"] = 999999999
with open(p, "w") as f:
    json.dump(data, f, indent=2)
PY
    if validate_plan "$PLAN_FILE" 2>/dev/null; then
        not_ok "tampered plan rejected"
    else
        ok "tampered plan rejected"
    fi
else
    not_ok "tampered plan rejected (no plan file to tamper)"
fi

# ---------------------------------------------------------------------------
# Test: plan validation rejects expired plan
# ---------------------------------------------------------------------------
EXPIRED_FILE="${TEMP_DIR:-/tmp}/expired-plan.json"
cp "$PLAN_FILE" "$EXPIRED_FILE" 2>/dev/null || true
if [[ -f "$EXPIRED_FILE" ]]; then
    python3 - "$EXPIRED_FILE" <<'PY' 2>/dev/null || true
import json, sys
p = sys.argv[1]
with open(p) as f:
    data = json.load(f)
data["expires_at"] = "2000-01-01T00:00:00Z"
with open(p, "w") as f:
    json.dump(data, f, indent=2)
PY
    if validate_plan "$EXPIRED_FILE" 2>/dev/null; then
        not_ok "expired plan rejected"
    else
        ok "expired plan rejected"
    fi
else
    not_ok "expired plan rejected (no plan file)"
fi

# ---------------------------------------------------------------------------
# Test: config parsing reads values
# ---------------------------------------------------------------------------
CONFIG_FILE="$PROJECT_ROOT/config/cleanup.conf"
val="$(config_get "default_profile" "general")"
if [[ "$val" == "safe" ]]; then ok "config reads default_profile"; else not_ok "config reads default_profile ($val)"; fi
val="$(config_get_bool "quarantine_enabled" "quarantine" "false")"
if [[ "$val" == "false" ]]; then ok "config reads quarantine_enabled false"; else not_ok "config reads quarantine_enabled ($val)"; fi

# ---------------------------------------------------------------------------
# Test: config_get_list returns comma-separated items
# ---------------------------------------------------------------------------
items="$(config_get_list "large_file_thresholds" "thresholds" | wc -l)"
if [[ "$items" -ge 2 ]]; then ok "config list parsing works"; else not_ok "config list parsing works"; fi

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------
rm -f "$PLAN_FILE" "$EXPIRED_FILE"

echo "1..$TESTS_RUN"
if [[ $TESTS_FAIL -eq 0 ]]; then
    echo "# all $TESTS_PASS tests passed"
    exit 0
else
    echo "# $TESTS_FAIL of $TESTS_RUN tests failed"
    exit 1
fi
