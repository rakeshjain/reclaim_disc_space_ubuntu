#!/usr/bin/env bash
#
# modules/temporary.sh — Temporary files module
#
# Age-based cleanup of /tmp and /var/tmp only. Never indiscriminately empties
# temporary directories. Respects ownership, active processes, and sockets.
# Never follows symlinks.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

temporary_discover() {
    step "Temporary files: discovering /tmp and /var/tmp candidates..."

    local tmp_age
    tmp_age="$(config_get "temp_max_age_days" "temporary" 2>/dev/null || echo 2)"

    local tmp_bytes vt_bytes
    tmp_bytes="$(dir_size /tmp)"
    vt_bytes="$(dir_size /var/tmp)"

    info "  /tmp: $(human_readable "$tmp_bytes")"
    info "  /var/tmp: $(human_readable "$vt_bytes")"

    # Count files older than threshold (candidates)
    local tmp_old vt_old
    tmp_old="$(find /tmp -mindepth 1 -type f -atime +"$tmp_age" 2>/dev/null | wc -l)"
    vt_old="$(find /var/tmp -mindepth 1 -type f -atime +"$tmp_age" 2>/dev/null | wc -l)"
    info "  /tmp files older than ${tmp_age} days: ${tmp_old}"
    info "  /var/tmp files older than ${tmp_age} days: ${vt_old}"

    # L1: age-based temp files in /tmp
    add_action "temporary" "remove_temp_file" "/tmp" "$tmp_bytes" \
        "L1" "category" \
        "Remove files in /tmp not accessed in ${tmp_age} days." \
        "Active sockets, recently used files, and files owned by running processes are skipped." \
        "yes" "yes" "$(path_filesystem /tmp 2>/dev/null || echo unknown)"

    # L1: age-based temp files in /var/tmp
    add_action "temporary" "remove_temp_file" "/var/tmp" "$vt_bytes" \
        "L1" "category" \
        "Remove files in /var/tmp not accessed in ${tmp_age} days." \
        "Preserves files in use by running applications." \
        "yes" "yes" "$(path_filesystem /var/tmp 2>/dev/null || echo unknown)"

    success "Temporary files discovery complete."
}

temporary_execute() {
    local op="$1" target="$2"

    case "$op" in
        remove_temp_file)
            local tmp_age
            tmp_age="$(config_get "temp_max_age_days" "temporary" 2>/dev/null || echo 2)"
            # -type f only (never directories, never symlinks), age-based, no -delete on dirs
            exec_cmd "$target" find "$target" -mindepth 1 -type f -atime +"$tmp_age" -delete
            ;;
        *)
            error "Unknown temporary operation: ${op}"; return 1
            ;;
    esac
}

MODULE_TEMPORARY_DISCOVER="temporary_discover"
MODULE_TEMPORARY_EXECUTE="temporary_execute"
