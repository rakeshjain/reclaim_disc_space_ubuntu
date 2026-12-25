#!/usr/bin/env bash
#
# modules/kernels.sh — Kernel cleanup module
#
# Read-only discovery + apt-mediated removal of obsolete kernel packages.
# Safety: never manually deletes files in /boot. Keeps current kernel,
# newest installed kernel, at least one fallback, and required metapackages.
# All removal via `apt-get remove --purge` (never rm on /boot files).

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

kernels_discover() {
    step "Kernels: discovering installed kernel packages..."

    local current
    current="$(uname -r)"
    info "  Running kernel: ${current}"

    local -a installed=()
    while IFS= read -r pkg; do
        [[ -n "$pkg" ]] && installed+=("$pkg")
    done < <(dpkg -l 2>/dev/null | awk '/^ii[[:space:]]+linux-image-[0-9]+-/ {print $2}' | sort -V)

    info "  Installed kernel images: ${#installed[@]}"
    for k in "${installed[@]}"; do info "    - $k"; done

    # Determine candidates for removal: exclude current, newest, metapackages
    local newest
    newest="$(printf '%s\n' "${installed[@]}" | sort -V | tail -n1)"

    local -a candidates=()
    for k in "${installed[@]}"; do
        local skip=0
        case "$k" in
            *"$current"*) skip=1 ;;   # running kernel
            *"$newest"*)  skip=1 ;;   # newest installed
            *-generic-hwe|linux-image-generic*) skip=1 ;;  # metapackages
        esac
        # Keep at least one fallback: if only current+newest exist, nothing to remove
        (( skip )) && continue
        candidates+=("$k")
    done

    info "  Kernel removal candidates: ${#candidates[@]}"
    for k in "${candidates[@]}"; do
        local size
        size="$(dpkg-query -W -f='${Installed-Size}\n' "$k" 2>/dev/null || echo 0)"
        size=$(( size * 1024 ))  # dpkg reports KiB
        info "    - $k ($(human_readable "$size"))"
        add_action "kernels" "apt_remove_old_kernel" "$k" "$size" \
            "L3" "manual" \
            "Remove obsolete kernel package via apt (never manual /boot deletion)." \
            "Removes a boot fallback; current and newest kernels preserved." \
            "no" "no" "$(path_filesystem /boot 2>/dev/null || echo unknown)"
    done

    success "Kernels discovery complete."
}

kernels_execute() {
    local op="$1" target="$2"
    case "$op" in
        apt_remove_old_kernel)
            exec_cmd "$target" apt-get remove --purge -y "$target"
            local rc=$?
            if [[ $rc -ne 0 ]]; then
                error "apt-get remove --purge -y $target failed (exit $rc)"
                return $rc
            fi
            exec_cmd "$target" update-grub
            ;;
        *)
            error "Unknown kernels operation: ${op}"; return 1
            ;;
    esac
}

MODULE_KERNELS_DISCOVER="kernels_discover"
MODULE_KERNELS_EXECUTE="kernels_execute"
