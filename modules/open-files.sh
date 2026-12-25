#!/usr/bin/env bash
#
# modules/open-files.sh — Deleted-but-open files module
#
# Read-only only. Uses lsof to identify deleted files still consuming disk
# space. Reports process name, PID, service, filesystem. Never kills
# processes or restarts services.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

open_files_discover() {
    step "Deleted open files: scanning for deleted-but-open files..."

    command_exists lsof || { info "  lsof not installed; skipping."; return 0; }

    local count=0
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        # lsof output: COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME
        local cmd pid user name
        cmd="$(echo "$line" | awk '{print $1}')"
        pid="$(echo "$line" | awk '{print $2}')"
        user="$(echo "$line" | awk '{print $3}')"
        name="$(echo "$line" | awk '{$1=$2=$3=$4=""; print substr($0,5)}' | sed 's/^ *//')"
        count=$((count + 1))
        info "  ${cmd} (pid ${pid}, user ${user}) holds deleted file: ${name}"
        add_action "open-files" "open_files_report" "$name" 0 \
            "L3" "manual" \
            "Report deleted-but-open file held by ${cmd} (pid ${pid}). Remediation: restart the process." \
            "Disk space is not reclaimed until the process closes/releases the file." \
            "no" "unknown" "$(path_filesystem "$name" 2>/dev/null || echo unknown)"
    done < <(lsof +L1 2>/dev/null | tail -n +2 || true)

    info "  Deleted-but-open files: ${count}"
    success "Deleted open files discovery complete (report-only)."
}

open_files_execute() {
    local op="$1" target="$2"
    case "$op" in
        open_files_report)
            info "Deleted-but-open file report (read-only) for ${target}; no action taken."
            ;;
        *)
            error "Unknown open-files operation: ${op}"; return 1
            ;;
    esac
}

MODULE_OPEN_FILES_DISCOVER="open_files_discover"
MODULE_OPEN_FILES_EXECUTE="open_files_execute"
