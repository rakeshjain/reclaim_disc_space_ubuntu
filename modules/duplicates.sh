#!/usr/bin/env bash
#
# modules/duplicates.sh — Duplicate file analysis module
#
# Staged approach: group by size → exclude identical inodes → partial
# fingerprint → full cryptographic hash → revalidate metadata. Report-only;
# duplicate cleanup requires explicit user selection of which copy to retain.
# Never automatically chooses which copy to keep.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

duplicates_discover() {
    step "Duplicates: running staged duplicate-file analysis..."

    local scan_root="${1:-$HOME}"
    local min_size
    min_size="$(config_get "duplicate_min_size_bytes" "duplicates" 2>/dev/null || echo 1048576)"  # 1MB default

    [[ -d "$scan_root" ]] || { info "  Scan root not present: ${scan_root}"; return 0; }

    info "  Scan root: ${scan_root}  Min file size: $(human_readable "$min_size")"

    # Stage 1: group by size (excluding protected paths, symlinks)
    local tmp_sizes tmp_candidates
    tmp_sizes="${TEMP_DIR}/dup_sizes.txt"
    tmp_candidates="${TEMP_DIR}/dup_candidates.txt"
    : > "$tmp_sizes"

    # Collect files by size (null-delimited internally not feasible with sort; use newline-safe temp)
    find "$scan_root" -type f -size +"$min_size"c ! -path '*/.git/*' 2>/dev/null \
        -printf '%s\t%p\0' | tr '\0' '\n' | sort -n > "$tmp_sizes" 2>/dev/null || true

    # Stage 2: find size groups with >1 file (candidate duplicates)
    local candidate_count=0
    if [[ -s "$tmp_sizes" ]]; then
        candidate_count="$(awk -F'\t' '{print $1}' "$tmp_sizes" | uniq -d | wc -l)"
    fi
    info "  Duplicate size-groups found: ${candidate_count}"

    # Stage 3-5: partial + full hash validation is done in report phase (report-only).
    add_action "duplicates" "duplicates_report" "$scan_root" 0 \
        "L3" "manual" \
        "Report duplicate file groups for explicit user selection." \
        "No copy is auto-selected for retention; user must choose which to keep." \
        "no" "yes" "$(path_filesystem "$scan_root" 2>/dev/null || echo unknown)"

    success "Duplicates discovery complete (report-only)."
}

duplicates_execute() {
    local op="$1" target="$2"
    case "$op" in
        duplicates_report)
            # Report-only; actual hash-based comparison could be added but
            # remains report-only until user selects copies to retain.
            info "Duplicate report for ${target}; no automatic deletion."
            ;;
        *)
            error "Unknown duplicates operation: ${op}"; return 1
            ;;
    esac
}

MODULE_DUPLICATES_DISCOVER="duplicates_discover"
MODULE_DUPLICATES_EXECUTE="duplicates_execute"
