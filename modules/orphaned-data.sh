#!/usr/bin/env bash
#
# modules/orphaned-data.sh — Orphaned application data module
#
# Investigates potentially abandoned data in /opt, /usr/local, /var/lib,
# /var/cache, ~/.cache, ~/.local/share, ~/.local/state. Does not assume
# data is orphaned merely because a package is removed. Unknown data is
# report-only.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

orphaned_data_discover() {
    step "Orphaned data: scanning common locations..."

    declare -A locations=(
        [/opt]="/opt"
        [/usr/local]="/usr/local"
        [/var/lib]="/var/lib"
        [/var/cache]="/var/cache"
        [~/.cache]="~/.cache"
        [~/.local/share]="~/.local/share"
        [~/.local/state]="~/.local/state"
    )

    local key dir bytes
    for key in "${!locations[@]}"; do
        dir="$(eval echo "${locations[$key]}")"
        [[ -d "$dir" ]] || continue
        bytes="$(dir_size "$dir")"
        info "  ${key}: $(human_readable "$bytes")"
        # Unknown application data → report-only (L4)
        add_action "orphaned-data" "orphaned_data_report" "$dir" "$bytes" \
            "L4" "manual" \
            "Report ${key} contents. Unknown data classified report-only." \
            "Do not assume orphaned merely because a package is uninstalled." \
            "no" "unknown" "$(path_filesystem "$dir" 2>/dev/null || echo unknown)"
    done

    success "Orphaned data discovery complete (report-only)."
}

orphaned_data_execute() {
    local op="$1" target="$2"
    case "$op" in
        orphaned_data_report)
            info "Orphaned-data report for ${target}; no action taken."
            ;;
        *)
            error "Unknown orphaned-data operation: ${op}"; return 1
            ;;
    esac
}

MODULE_ORPHANED_DATA_DISCOVER="orphaned_data_discover"
MODULE_ORPHANED_DATA_EXECUTE="orphaned_data_execute"
