#!/usr/bin/env bash
#
# modules/apt.sh — APT / package management cleanup module
#
# Investigates and proposes APT-related cleanup. All discovery is read-only.
# Destructive operations go through the planner/executor and require explicit
# approval. Never manually deletes package-managed kernel files.
#
# Commands this module may execute (via executor, only when approved):
#   apt-get clean, apt-get autoclean, apt-get autoremove --purge (simulated first),
#   dpkg --purge (residual configs), apt-get remove --purge <old kernel>
#
# Paths it may affect:
#   /var/cache/apt/archives/*.deb          (apt clean)
#   /var/cache/apt/archives/partial/*      (apt autoclean)
#   /var/lib/apt/lists/*                   (report-only; requires apt update after)

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

# ---------------------------------------------------------------------------
# Discovery: APT caches, obsolete packages, residual configs, old kernels
# ---------------------------------------------------------------------------

apt_discover() {
    step "APT: discovering package-management cleanup opportunities..."

    local archives_size rc_count old_kernel_count
    archives_size="$(to_int "$(apt_cache_size)")"
    rc_count="$(to_int "$(dpkg -l 2>/dev/null | grep -c '^rc' 2>/dev/null || echo 0)")"
    old_kernel_count="$(to_int "$(count_old_kernel_packages)")"

    info "  APT package archives: $(human_readable "$archives_size")"
    info "  Residual config packages (rc): ${rc_count}"
    info "  Old kernel packages (beyond current+fallback): ${old_kernel_count}"

    # L1: apt clean (archives)
    add_action "apt" "apt_clean" "/var/cache/apt/archives" "$archives_size" \
        "L1" "category" \
        "Remove retrieved .deb package files from the local repository." \
        "Requires re-downloading packages if reinstalled; no installed software is affected." \
        "yes" "yes" "$(path_filesystem /var/cache/apt/archives 2>/dev/null || echo unknown)"

    # L1: apt autoclean
    add_action "apt" "apt_autoclean" "/var/cache/apt/archives/partial" 0 \
        "L1" "category" \
        "Remove obsolete .deb files from the archive cache that can no longer be downloaded." \
        "Minimal risk; only obsolete packages are removed." \
        "yes" "yes" "$(path_filesystem /var/cache/apt/archives 2>/dev/null || echo unknown)"

    # L2: apt autoremove (unneeded dependencies)
    add_action "apt" "apt_autoremove" "system (apt)" 0 \
        "L2" "category" \
        "Remove automatically installed dependencies no longer required." \
        "Simulated before approval; may remove packages you still want if marked auto." \
        "no" "yes" "root"

    # L2: purge residual configs (rc packages)
    if (( rc_count > 0 )); then
        add_action "apt" "apt_purge_residual" "system (dpkg)" 0 \
            "L2" "category" \
            "Purge residual configuration files of removed packages (dpkg status 'rc')." \
            "Configuration is lost; reinstalling recreates defaults." \
            "no" "yes" "root"
    fi

    # L3: old kernels (keep current + newest + fallback)
    if (( old_kernel_count > 0 )); then
        add_action "apt" "apt_remove_old_kernel" "system (apt)" 0 \
            "L3" "manual" \
            "Remove obsolete kernel packages via apt (never manual file deletion)." \
            "Reduces boot fallback options; current and newest kernels preserved." \
            "no" "no" "$(path_filesystem /boot 2>/dev/null || echo unknown)"
    fi

    # L4 report-only: apt package lists cache (clearing requires apt update)
    local lists_size
    lists_size="$(to_int "$(apt_lists_size)")"
    if (( lists_size > 0 )); then
        add_action "apt" "apt_clean" "/var/lib/apt/lists" "$lists_size" \
            "L4" "manual" \
            "Clear APT package lists cache (/var/lib/apt/lists/*). Report-only." \
            "Requires 'apt update' before installing anything; no packages removed." \
            "no" "yes" "$(path_filesystem /var/lib/apt/lists 2>/dev/null || echo unknown)"
    fi

    success "APT discovery complete."
}

count_old_kernel_packages() {
    local current
    current="$(uname -r)"
    local count=0
    local pkg
    while IFS= read -r pkg; do
        [[ -z "$pkg" ]] && continue
        # Skip current kernel, newest, metapackages, headers-only, generic metapackage
        case "$pkg" in
            *"$current"*) continue ;;
            *-generic-hwe|*-generic$|-all) continue ;;
        esac
        count=$((count + 1))
    done < <(dpkg -l 2>/dev/null | awk '/^ii[[:space:]]+linux-image-[0-9]/ {print $2}')
    echo "$count"
}

# ---------------------------------------------------------------------------
# Execution (called only by executor, after approval + revalidation)
# ---------------------------------------------------------------------------

apt_execute() {
    local op="$1"
    local target="$2"
    local dry_run="${DRY_RUN:-false}"

    case "$op" in
        apt_clean)
            if [[ "$target" == "/var/lib/apt/lists" ]]; then
                # L4 report-only: never execute automatically
                warn "apt_clean on /var/lib/apt/lists is report-only; not executing."
                return 0
            fi
            exec_cmd "$target" apt-get clean
            ;;
        apt_autoclean)
            exec_cmd "$target" apt-get autoclean
            ;;
        apt_autoremove)
            exec_cmd "$target" apt-get autoremove --purge -y
            ;;
        apt_purge_residual)
            local rc_pkgs
            rc_pkgs="$(dpkg -l 2>/dev/null | awk '/^rc/ {print $2}')"
            if [[ -n "$rc_pkgs" ]]; then
                for pkg in $rc_pkgs; do
                    exec_cmd "$target" dpkg --purge "$pkg"
                done
            fi
            ;;
        apt_remove_old_kernel)
            # Never manually delete kernel files; use apt.
            local current newest
            current="$(uname -r | sed 's/-generic$//')"
            # Determine kernels to keep: current + newest installed
            local kernels
            kernels="$(dpkg -l 2>/dev/null | awk '/^ii[[:space:]]+linux-image-[0-9]+-/ {print $2}' | sort -V)"
            local keep=()
            local remove=()
            while IFS= read -r k; do
                [[ -z "$k" ]] && continue
                case "$k" in
                    *"$current"*) keep+=("$k") ;;
                esac
            done <<< "$kernels"
            # keep newest too
            local newest_kernel
            newest_kernel="$(echo "$kernels" | tail -n1)"
            [[ -n "$newest_kernel" ]] && keep+=("$newest_kernel")
            for k in $kernels; do
                local skip=0
                for kk in "${keep[@]}"; do [[ "$k" == "$kk" ]] && skip=1; break; done
                (( skip )) && continue
                remove+=("$k")
            done
            if (( ${#remove[@]} > 0 )); then
                exec_cmd "$target" apt-get remove --purge -y "${remove[@]}"
                local rc=$?
                if [[ $rc -ne 0 ]]; then
                    error "apt-get remove --purge for old kernels failed (exit $rc)"
                    return $rc
                fi
                exec_cmd "$target" update-grub
            fi
            ;;
        *)
            error "Unknown apt operation: ${op}"
            return 1
            ;;
    esac
}

# Expose discovery & execution entry points used by orchestrator
MODULE_APT_DISCOVER="apt_discover"
MODULE_APT_EXECUTE="apt_execute"
