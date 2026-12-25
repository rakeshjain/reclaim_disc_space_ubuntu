#!/usr/bin/env bash
#
# modules/large-files.sh — Large file discovery module
#
# Report-only. Identifies large files above configurable thresholds across
# approved filesystems. Never deletes a file solely based on size.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

large_files_discover() {
    step "Large files: discovering large files..."

    local thresholds
    thresholds="$(config_get_list "large_file_thresholds" "large-files" 2>/dev/null || echo 104857600,536870912,1073741824)"
    local threshold
    threshold="${thresholds%%,*}"

    local scan_roots
    scan_roots="$(config_get_list "scan_paths" "scan" 2>/dev/null || echo "/home,/var/log,/var/cache,/opt,/usr/local")"

    info "  Threshold (largest): $(human_readable "$threshold")"

    local root
    local count=0
    for root in $(echo "$scan_roots" | tr ',' ' '); do
        [[ -d "$root" ]] || continue
        while IFS= read -r -d '' f; do
            # skip protected paths
            if is_under_protected "$f"; then continue; fi
            local size fstype owner mtime ftype
            size="$(stat -c %s "$f" 2>/dev/null || echo 0)"
            fstype="$(df --output=fstype "$f" 2>/dev/null | tail -1 | tr -d ' ')"
            owner="$(stat -c %U "$f" 2>/dev/null || echo unknown)"
            mtime="$(stat -c %y "$f" 2>/dev/null || echo unknown)"
            ftype="$(file -b "$f" 2>/dev/null | cut -c1-60 || echo unknown)"
            count=$((count + 1))
            info "  $f  $(human_readable "$size")  $owner  $ftype  $mtime  $fstype"
        done < <(find "$root" -type f -size +"$threshold"c -print0 2>/dev/null)
    done

    info "  Large files reported: ${count}"
    add_action "large-files" "large_files_report" "approved filesystems" 0 \
        "L4" "manual" \
        "Report large files above threshold. Never deleted based on size alone." \
        "Size alone is not a basis for deletion." \
        "no" "unknown" "root"

    success "Large files discovery complete (report-only)."
}

large_files_execute() {
    local op="$1" target="$2"
    case "$op" in
        large_files_report)
            info "Large-file report (read-only) for ${target}; no action taken."
            ;;
        *)
            error "Unknown large-files operation: ${op}"; return 1
            ;;
    esac
}

MODULE_LARGE_FILES_DISCOVER="large_files_discover"
MODULE_LARGE_FILES_EXECUTE="large_files_execute"
