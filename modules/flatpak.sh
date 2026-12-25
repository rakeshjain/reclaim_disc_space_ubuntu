#!/usr/bin/env bash
#
# modules/flatpak.sh — Flatpak module
#
# Read-only discovery + supported flatpak maintenance. Handles system-wide
# and user installations separately. Preserves installed applications and user data.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

flatpak_discover() {
    step "Flatpak: discovering flatpak cleanup opportunities..."

    command_exists flatpak || { info "  flatpak not installed; report-only."; return 0; }

    local sys_size user_size
    sys_size="$(dir_size /var/lib/flatpak 2>/dev/null || echo 0)"
    user_size="$(dir_size ~/.local/share/flatpak 2>/dev/null || echo 0)"

    info "  system-wide flatpak: $(human_readable "$sys_size")"
    info "  user flatpak: $(human_readable "$user_size")"

    # L2: uninstall unused runtimes/extensions via flatpak uninstall --unused
    add_action "flatpak" "flatpak_uninstall_unused" "system (flatpak)" 0 \
        "L2" "category" \
        "Remove unused Flatpak runtimes and extensions via 'flatpak uninstall --unused'." \
        "Shared runtimes must be re-downloaded if a dependent app is reinstalled." \
        "no" "yes" "$(path_filesystem /var/lib/flatpak 2>/dev/null || echo unknown)"

    # L3: application caches (report-only, explicit approval)
    add_action "flatpak" "flatpak_uninstall_unused" "~/.var/app caches" 0 \
        "L3" "manual" \
        "Clear Flatpak application caches. Report-only by default." \
        "App-specific cached data lost; regenerable on next run." \
        "no" "yes" "$(path_filesystem ~/.var/app 2>/dev/null || echo unknown)"

    success "Flatpak discovery complete."
}

flatpak_execute() {
    local op="$1" target="$2"
    case "$op" in
        flatpak_uninstall_unused)
            run_cmd flatpak uninstall --unused -y
            ;;
        *)
            error "Unknown flatpak operation: ${op}"; return 1
            ;;
    esac
}

MODULE_FLATPAK_DISCOVER="flatpak_discover"
MODULE_FLATPAK_EXECUTE="flatpak_execute"
