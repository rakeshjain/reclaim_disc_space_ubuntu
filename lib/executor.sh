#!/usr/bin/env bash
#
# lib/executor.sh — Least-privilege execution & confirmation handling
#
# Executes approved actions from DISCOVERED_ACTIONS (or a loaded plan).
# Privileged operations use sudo per-command; user-space actions run as the
# real user. Every target is revalidated immediately before execution
# (symlink, mount, protected-path, pseudo-filesystem checks).

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/safety.sh"

QUARANTINE_DIR=""
QUARANTINE_MANIFEST="${TEMP_DIR}/quarantine_manifest.txt"

# ---------------------------------------------------------------------------
# Initialize quarantine (optional, disabled by default)
# ---------------------------------------------------------------------------
init_quarantine() {
    local q_enabled
    q_enabled="$(config_get_bool "quarantine_enabled" "quarantine" "false")"
    if [[ "$q_enabled" == "true" ]]; then
        QUARANTINE_DIR="${TEMP_DIR}/quarantine"
        mkdir -p "$QUARANTINE_DIR"
        chmod 700 "$QUARANTINE_DIR"
        : > "$QUARANTINE_MANIFEST"
        info "Quarantine enabled: ${QUARANTINE_DIR}"
    fi
}

# ---------------------------------------------------------------------------
# Copy a file to quarantine (same-filesystem preferred, verify before delete)
# ---------------------------------------------------------------------------
quarantine_file() {
    local src="$1"
    [[ -n "$QUARANTINE_DIR" ]] || return 0
    local base
    base="$(basename "$src")"
    local dest="${QUARANTINE_DIR}/${base}"
    # Avoid overwriting
    local i=1
    while [[ -e "$dest" ]]; do
        dest="${QUARANTINE_DIR}/${base}.$i"
        i=$((i+1))
    done
    if cp -p "$src" "$dest" 2>/dev/null; then
        # verify
        if cmp -s "$src" "$dest"; then
            echo "$src -> $dest" >> "$QUARANTINE_MANIFEST"
            info "Quarantined: $src -> $dest"
        else
            warn "Quarantine verification failed for $src; keeping original."
            rm -f "$dest"
            return 1
        fi
    else
        warn "Could not quarantine $src."
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Look up the discover/execute functions for a module
# ---------------------------------------------------------------------------
module_discover_fn() {
    local mod="$1"
    local var="MODULE_${mod^^}_DISCOVER"
    var="${var//-/_}"
    echo "${!var:-}"
}

module_execute_fn() {
    local mod="$1"
    local var="MODULE_${mod^^}_EXECUTE"
    var="${var//-/_}"
    echo "${!var:-}"
}

# ---------------------------------------------------------------------------
# Least-privilege command router
#
# System-path targets (outside $HOME) are executed with sudo per-command.
# User-path targets (under $HOME) run as the invoking (real) user.
# The script itself never requires root; only individual privileged
# operations elevate via sudo. Dry-run is respected.
# ---------------------------------------------------------------------------
exec_cmd() {
    local target="$1"; shift
    local cmd=("$@")
    local privileged=false
    case "$target" in
        "$HOME"|"$HOME"/* ) privileged=false ;;
        /tmp|/var/tmp|/tmp/*|/var/tmp/* ) privileged=false ;;
        * ) privileged=true ;;
    esac
    if [[ "$privileged" == "true" && "$EUID" -ne 0 ]]; then
        run_cmd_sudo "${cmd[@]}"
    else
        run_cmd "${cmd[@]}"
    fi
}

# ---------------------------------------------------------------------------
# Decide the risk-based confirmation requirement
# ---------------------------------------------------------------------------
needs_confirmation() {
    local risk="$1" profile="$2"
    case "$risk" in
        L1)
            # Low risk: eligible for approved safe cleanup. Confirm in clean mode.
            [[ "$profile" == "safe" || "$profile" == "deep" || "$profile" == "aggressive" ]]
            ;;
        L2|L3)
            return 0
            ;;
        L4)
            return 2   # report-only: never execute
            ;;
        *)
            return 0
            ;;
    esac
}

# ---------------------------------------------------------------------------
# Execute a single action (after approval)
# ---------------------------------------------------------------------------
execute_action() {
    local record="$1"
    # Split the pipe-separated record with IFS scoped to this read only;
    # do NOT leak IFS='|' into callees (validate_path_safe / safety checks
    # iterate newline-separated lists and would break under IFS='|').
    local -a fields=()
    IFS='|' read -ra fields <<< "$record"
    local id="${fields[0]}" module="${fields[1]}" op="${fields[2]}"
    local target="${fields[3]}" bytes="${fields[4]}" risk="${fields[5]}"
    local approval="${fields[6]}" desc="${fields[7]}" cons="${fields[8]}"
    local rev="${fields[9]}" reg="${fields[10]}" fs="${fields[11]}"

    # Expand tilde and relative home references to absolute paths.
    case "$target" in
        \~*) target="${HOME}${target#\~}" ;;      # ~ or ~/path
        ~*/*) target="${HOME}/${target#*/}" ;;    # ~user/path (not supported -> falls to HOME)
    esac

    # A target that is not a filesystem path (e.g. a bare package name such as
    # linux-image-5.15.0-60-generic, or "system (apt)") is not subject to
    # filesystem path validation. Module execute functions are responsible for
    # using such targets correctly (only via allowlisted operations).
    is_filesystem_path() { [[ "$1" == /* ]]; }

    # Path safety: reject empty, relative, traversal, null, protected paths.
    # Non-path (package-name) targets are exempted here; they are still gated by
    # the operation allowlist and confirmation below.
    if is_filesystem_path "$target" && ! validate_path_safe "$target" "${module}/${op}"; then
        SKIPPED_ACTIONS+=("$record")
        return 1
    fi

    # L4 = report-only, never execute
    if [[ "$risk" == "L4" ]]; then
        warn "[$id] ${module}/${op}: L4 report-only, not executed."
        SKIPPED_ACTIONS+=("$record")
        return 0
    fi

    # Validate operation is allowlisted
    if ! is_allowed_operation "$op"; then
        error "[$id] Disallowed operation '${op}'; skipping."
        SKIPPED_ACTIONS+=("$record")
        return 1
    fi

    # Confirmation (risk-aware: L2/L3 require confirmation; L1 auto-approves
    # only with --yes, handled inside confirm()). Never execute L2/L3 without
    # explicit approval in non-interactive clean mode.
    if [[ "$risk" == "L2" || "$risk" == "L3" || "$approval" == "manual" ]]; then
        if [[ "$risk" == "L3" ]]; then
            if ! confirm_typed "$id" "$desc"; then
                SKIPPED_ACTIONS+=("$record"); return 0
            fi
        else
            if ! confirm "$desc" "$risk"; then
                SKIPPED_ACTIONS+=("$record"); return 0
            fi
        fi
    fi

    # Revalidate target immediately before execution (TOCTOU guard).
    # Non-path (package-name) targets are skipped: revalidation checks
    # filesystem existence/symlinks/mounts, which are meaningless for packages.
    if is_filesystem_path "$target" && ! revalidate_target "$target" "${module}/${op}"; then
        SKIPPED_ACTIONS+=("$record")
        return 0
    fi

    # Quarantine single-file destructive targets before removal, when enabled.
    # Bulk find -delete operations cannot be quarantined per-file; they are
    # documented as unrecoverable. Fail closed: if quarantine fails, skip the
    # action rather than delete without a recoverable copy.
    if is_filesystem_path "$target" && [[ -f "$target" ]]; then
        if [[ -n "${QUARANTINE_DIR:-}" ]]; then
            if ! quarantine_file "$target"; then
                warn "[$id] Quarantine failed for ${target}; skipping destructive action."
                SKIPPED_ACTIONS+=("$record")
                return 1
            fi
        fi
    fi

    # Resolve the module execute function
    local fn
    fn="$(module_execute_fn "$module")"
    if [[ -z "$fn" ]] || ! declare -f "$fn" >/dev/null 2>&1; then
        error "[$id] No execute function for module '${module}'"
        SKIPPED_ACTIONS+=("$record")
        return 1
    fi

    info "[$id] Executing ${module}/${op} on ${target} (risk ${risk})"
    # Module execute functions use run_cmd / run_cmd_sudo internally for
    # least-privilege execution; they run in this process so functions are
    # available and sudo is applied per-command only.
    "$fn" "$op" "$target"
    local rc=$?
    if [[ $rc -eq 0 ]]; then
        success "[$id] Completed: ${module}/${op}"
        EXECUTED_ACTIONS+=("$record")
        TOTAL_RECLAIMED_BYTES=$((TOTAL_RECLAIMED_BYTES + bytes))
    else
        error "[$id] Failed (exit $rc): ${module}/${op} on ${target}"
        ERRORS+=("${id}: ${module}/${op} failed with exit $rc")
    fi
    return $rc
}

# ---------------------------------------------------------------------------
# Execute all pending actions that match an optional module filter
# ---------------------------------------------------------------------------
execute_pending() {
    local module_filter="${1:-}"
    local count=0 executed=0 skipped=0
    local record
    for record in "${DISCOVERED_ACTIONS[@]}"; do
        # Split with IFS scoped to this read only (see execute_action).
        local -a fields=()
        IFS='|' read -ra fields <<< "$record"
        local mod="${fields[1]}"
        [[ -n "$module_filter" && "$mod" != "$module_filter" ]] && continue
        count=$((count+1))
        if execute_action "$record"; then
            executed=$((executed+1))
        else
            skipped=$((skipped+1))
        fi
    done
    info "Execution summary: ${count} actions, ${executed} executed, ${skipped} skipped"
}
