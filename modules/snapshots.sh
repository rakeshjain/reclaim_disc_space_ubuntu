#!/usr/bin/env bash
#
# modules/snapshots.sh — Backups & filesystem snapshots module
#
# Read-only discovery of Timeshift, Btrfs/ZFS/LVM snapshots, application
# backups, database backups, ISOs, disk images. Never deletes snapshots or
# backups automatically. Supported snapshot-management commands only for
# separately approved operations.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

snapshots_discover() {
    step "Snapshots: discovering backups & snapshots..."

    declare -A locations=(
        [timeshift]="/timeshift"
        [timeshift_home]="~/.timeshift"
        [btrfs_snapshots]="/.snapshots"
        [lvm]="/dev/mapper"
        [app_backups]="~/backups"
        [isos]="~/*.iso"
    )

    local key dir bytes
    for key in "${!locations[@]}"; do
        dir="$(eval echo "${locations[$key]}")"
        if [[ -d "$dir" ]] || [[ -e "$dir" ]]; then
            bytes="$(dir_size "$dir" 2>/dev/null || echo 0)"
            info "  ${key} (${dir}): $(human_readable "$bytes")"
            add_action "snapshots" "snapshots_report" "$dir" "$bytes" \
                "L4" "manual" \
                "Report ${key}. Never auto-deleted; uses supported snapshot commands only." \
                "Backups/snapshots are recovery points; deleting them reduces recoverability." \
                "no" "unknown" "$(path_filesystem "$dir" 2>/dev/null || echo unknown)"
        fi
    done

    # Detect btrfs/zfs
    if command_exists btrfs; then info "  btrfs tool present"; fi
    if command_exists zfs; then info "  zfs tool present"; fi

    success "Snapshots discovery complete (report-only)."
}

snapshots_execute() {
    local op="$1" target="$2"
    case "$op" in
        snapshots_report)
            info "Snapshots report (read-only) for ${target}; no action taken."
            ;;
        *)
            error "Unknown snapshots operation: ${op}"; return 1
            ;;
    esac
}

MODULE_SNAPSHOTS_DISCOVER="snapshots_discover"
MODULE_SNAPSHOTS_EXECUTE="snapshots_execute"
