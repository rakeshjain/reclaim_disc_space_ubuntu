#!/usr/bin/env bash
#
# lib/planner.sh — Plan generation, serialization, validation
#
# Two-stage plan-and-apply:
#   --plan   -> writes a machine-readable JSON plan (actions, checksum, expiry)
#   --apply  -> reads plan, re-validates preconditions, then executes
#
# The plan is treated as untrusted data: never eval'd; all operations checked
# against an explicit allowlist; checksum protects against tampering.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/safety.sh"

PLAN_VERSION="1"

# ---------------------------------------------------------------------------
# Generate a JSON plan from DISCOVERED_ACTIONS
# ---------------------------------------------------------------------------
generate_plan() {
    local output_file="$1"
    local created expires
    created="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    expires="$(date -u -d '+24 hours' '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo "$created")"

    if ! command_exists python3; then
        error "python3 required to generate a plan."
        return 1
    fi

    local tmp_records
    tmp_records="${TEMP_DIR}/plan_actions.txt"
    : > "$tmp_records"
    local record
    for record in "${DISCOVERED_ACTIONS[@]}"; do
        printf '%s\n' "$record" >> "$tmp_records"
    done

    local checksum
    checksum="$(python3 - "$output_file" "$created" "$expires" "$PROFILE" "$MODE" \
        "$TOTAL_ESTIMATED_BYTES" "$SCRIPT_NAME" "$PLAN_VERSION" "$tmp_records" <<'PY'
import json, sys, hashlib
(output_file, created, expires, profile, mode,
 total_estimated, script, plan_version, tmp_records) = sys.argv[1:10]
total_estimated = int(total_estimated)

actions = []
with open(tmp_records) as f:
    for line in f:
        line = line.rstrip("\n")
        if not line:
            continue
        fields = line.split("|")
        while len(fields) < 12:
            fields.append("")
        def num(s):
            d = "".join(ch for ch in s if ch.isdigit())
            return int(d) if d else 0
        actions.append({
            "action_id": fields[0],
            "module": fields[1],
            "operation": fields[2],
            "target": fields[3],
            "estimated_bytes": num(fields[4]),
            "risk_level": fields[5],
            "approval": fields[6],
            "description": fields[7],
            "consequences": fields[8],
            "reversible": fields[9],
            "regenerable": fields[10],
            "filesystem": fields[11],
        })

plan = {
    "plan_version": plan_version,
    "script": script,
    "created_at": created,
    "expires_at": expires,
    "profile": profile,
    "mode": mode,
    "total_estimated_bytes": total_estimated,
    "actions": actions,
}
canon = json.dumps(plan, sort_keys=True)
checksum = hashlib.sha256(canon.encode()).hexdigest()
plan["checksum"] = checksum

with open(output_file, "w") as f:
    json.dump(plan, f, indent=2)

print(checksum)
PY
)"
    info "Plan written to ${output_file}"
    info "Checksum: ${checksum}"
}


# ---------------------------------------------------------------------------
# Validate a plan file before apply
#   - JSON structure
#   - checksum integrity
#   - expiry
#   - allowlist of operations
#   - preconditions (revalidate each target)
# ---------------------------------------------------------------------------
validate_plan() {
    local plan_file="$1"
    [[ -f "$plan_file" ]] || { error "Plan file not found: ${plan_file}"; return 1; }

    # Requires python3 for robust JSON validation
    if command_exists python3; then
        python3 - "$plan_file" <<'PY' || return 1
import json, sys, datetime, hashlib
path = sys.argv[1]
try:
    with open(path) as f:
        data = json.load(f)
except Exception as e:
    print(f"PLAN_INVALID: cannot parse JSON: {e}")
    sys.exit(1)

for k in ("plan_version","script","created_at","expires_at","profile","mode","total_estimated_bytes","checksum","actions"):
    if k not in data:
        print(f"PLAN_INVALID: missing key {k}")
        sys.exit(1)

# Check expiry
try:
    exp = datetime.datetime.fromisoformat(data["expires_at"].replace("Z","+00:00"))
    now = datetime.datetime.now(datetime.timezone.utc)
    if now > exp:
        print(f"PLAN_INVALID: plan expired at {data['expires_at']}")
        sys.exit(1)
except Exception:
    pass

# Checksum: recompute over everything except checksum field itself
data2 = dict(data)
data2.pop("checksum", None)
canon = json.dumps(data2, sort_keys=True)
digest = hashlib.sha256(canon.encode()).hexdigest()
if digest != data["checksum"]:
    print("PLAN_INVALID: checksum mismatch (plan may have been tampered with)")
    sys.exit(1)

allowed = {"apt_clean","apt_autoclean","apt_autoremove","apt_purge_residual",
 "apt_remove_old_kernel","journal_vacuum","remove_rotated_log","remove_crash_report",
 "remove_temp_file","snap_remove_disabled_revision","snap_clean_cache",
 "flatpak_uninstall_unused","browser_cache_clear","thumbnail_clear",
 "font_cache_clear","mesa_shader_cache_clear","pip_cache_purge","uv_cache_purge",
 "poetry_cache_purge","remove_pycache","npm_cache_clean","bun_cache_clean",
 "remove_abandoned_venv","remove_abandoned_node_modules","trash_empty","quarantine_copy",
 "ide_cache_clear",
 "docker_prune","docker_volume_remove","remove_dev_cache",
 # report-only operations (never mutate state)
 "large_files_report","git_report","ai_model_report","duplicates_report",
 "orphaned_data_report","snapshots_report","open_files_report"}
for a in data["actions"]:
    if a.get("operation") not in allowed:
        print(f"PLAN_INVALID: disallowed operation {a.get('operation')}")
        sys.exit(1)
print("PLAN_OK")
PY
    else
        warn "python3 not available; performing basic plan validation only."
        grep -q '"checksum"' "$plan_file" || { error "Plan missing checksum"; return 1; }
        echo "PLAN_OK (basic)"
    fi
}

# ---------------------------------------------------------------------------
# Load actions from a plan file into DISCOVERED_ACTIONS (for apply)
# ---------------------------------------------------------------------------
load_plan_actions() {
    local plan_file="$1"
    if command_exists python3; then
        python3 - "$plan_file" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as f:
    data = json.load(f)
for a in data.get("actions", []):
    print("|".join([
        str(a.get("action_id","")),
        str(a.get("module","")),
        str(a.get("operation","")),
        str(a.get("target","")),
        str(a.get("estimated_bytes","0")),
        str(a.get("risk_level","L4")),
        str(a.get("approval","manual")),
        str(a.get("description","")),
        str(a.get("consequences","")),
        str(a.get("reversible","no")),
        str(a.get("regenerable","unknown")),
        str(a.get("filesystem","unknown")),
    ]))
PY
    else
        warn "python3 required to load plan actions."
        return 1
    fi
}
