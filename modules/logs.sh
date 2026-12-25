#!/usr/bin/env bash
#
# modules/logs.sh — System logs & crash data module
#
# Read-only discovery + supported cleanup. Uses journalctl --vacuum for the
# journal (never manual deletion of active journal files). Removes rotated /
# compressed logs and crash reports. Never truncates active application logs.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

logs_discover() {
    step "Logs: discovering system log & crash data..."

    local journal_bytes log_bytes crash_bytes coredump_bytes
    journal_bytes="$(journalctl --disk-usage 2>/dev/null | awk '{gsub(/[^0-9.]/,""); print $NF*1048576}' || echo 0)"
    log_bytes="$(dir_size /var/log)"
    crash_bytes="$(dir_size /var/crash)"
    coredump_bytes="$(dir_size /var/lib/systemd/coredump)"

    info "  systemd journal: $(human_readable "$journal_bytes")"
    info "  /var/log: $(human_readable "$log_bytes")"
    info "  /var/crash: $(human_readable "$crash_bytes")"
    info "  /var/lib/systemd/coredump: $(human_readable "$coredump_bytes")"

    # L2: journal vacuum (supported mechanism)
    add_action "logs" "journal_vacuum" "systemd journal" "$journal_bytes" \
        "L2" "category" \
        "Vacuum systemd journal to a retention policy (journalctl --vacuum-time / --vacuum-size)." \
        "Older journal entries are lost; recent troubleshooting info preserved." \
        "no" "yes" "$(path_filesystem /var/log/journal 2>/dev/null || echo unknown)"

    # L1: rotated / compressed historical logs (not active logs)
    add_action "logs" "remove_rotated_log" "/var/log" "$log_bytes" \
        "L1" "category" \
        "Remove rotated and compressed historical log files (*.gz, *.log.*, *.1)." \
        "Archived history lost; active log files are never touched." \
        "yes" "yes" "$(path_filesystem /var/log 2>/dev/null || echo unknown)"

    # L2: crash reports
    if (( crash_bytes > 0 )); then
        add_action "logs" "remove_crash_report" "/var/crash" "$crash_bytes" \
            "L2" "category" \
            "Remove apport crash reports in /var/crash." \
            "Crash diagnostics lost; useful for post-mortem troubleshooting." \
            "no" "yes" "$(path_filesystem /var/crash 2>/dev/null || echo unknown)"
    fi

    # L2: coredumps
    if (( coredump_bytes > 0 )); then
        add_action "logs" "remove_crash_report" "/var/lib/systemd/coredump" "$coredump_bytes" \
            "L2" "category" \
            "Remove systemd coredumps." \
            "Core dump data lost; needed for debugging crashes." \
            "no" "yes" "$(path_filesystem /var/lib/systemd/coredump 2>/dev/null || echo unknown)"
    fi

    success "Logs discovery complete."
}

logs_execute() {
    local op="$1" target="$2"

    case "$op" in
        journal_vacuum)
            # Read retention from config, defaults
            local vt vs
            vt="$(config_get "journal_vacuum_time" "logs" 2>/dev/null || echo "7d")"
            vs="$(config_get "journal_vacuum_size" "logs" 2>/dev/null || echo "100M")"
            exec_cmd "$target" journalctl --vacuum-time="$vt" --vacuum-size="$vs"
            ;;
        remove_rotated_log)
            # Only remove rotated/compressed files, never active logs.
            exec_cmd "$target" find "$target" -type f \( -name '*.gz' -o -name '*.log.*' -o -name '*.1' -o -name '*.old' \) -delete
            ;;
        remove_crash_report)
            # Only remove apport crash report files, not the whole tree.
            exec_cmd "$target" find "$target" -type f -name '*.crash' -delete
            ;;
        *)
            error "Unknown logs operation: ${op}"; return 1
            ;;
    esac
}

MODULE_LOGS_DISCOVER="logs_discover"
MODULE_LOGS_EXECUTE="logs_execute"
