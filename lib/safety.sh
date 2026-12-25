#!/usr/bin/env bash
#
# lib/safety.sh — Safety validation for ubuntu-deep-clean.sh
#
# Implements the hard-coded safety policy:
#   - Protected paths (hard-coded + configurable, strengthen-only)
#   - Path traversal / symlink-race / TOCTOU guards
#   - Mount-point boundary enforcement (no crossing unexpected mounts)
#   - Operation allowlist (no eval, no dynamic execution)
#   - Empty / relative / malicious path rejection
#
# All functions are read-only queries unless explicitly documented as mutating.

set -uo pipefail

# Source common if not already loaded
if [[ -z "${SCRIPT_NAME:-}" ]]; then
    # shellcheck source=./common.sh
    source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
fi

# ---------------------------------------------------------------------------
# Allowed destructive operations (explicit allowlist). Every action the
# executor may perform must match one of these operation types.
# ---------------------------------------------------------------------------
ALLOWED_OPERATIONS=(
    apt_clean
    apt_autoclean
    apt_autoremove
    apt_purge_residual
    apt_remove_old_kernel
    docker_prune
    docker_volume_remove
    ide_cache_clear
    remove_dev_cache
    journal_vacuum
    remove_rotated_log
    remove_crash_report
    remove_temp_file
    snap_remove_disabled_revision
    snap_clean_cache
    flatpak_uninstall_unused
    browser_cache_clear
    thumbnail_clear
    font_cache_clear
    mesa_shader_cache_clear
    pip_cache_purge
    uv_cache_purge
    poetry_cache_purge
    remove_pycache
    npm_cache_clean
    bun_cache_clean
    remove_abandoned_venv
    remove_abandoned_node_modules
    trash_empty
    quarantine_copy
)

is_allowed_operation() {
    local op="$1"
    local allowed
    for allowed in "${ALLOWED_OPERATIONS[@]}"; do
        [[ "$allowed" == "$op" ]] && return 0
    done
    return 1
}

# ---------------------------------------------------------------------------
# Reject empty, relative, or suspicious path values
# ---------------------------------------------------------------------------
validate_path_safe() {
    local path="$1"
    local context="${2:-cleanup}"

    # Empty
    [[ -z "$path" ]] && { error "Refusing empty path (${context})"; return 1; }

    # Must be absolute
    is_absolute "$path" || { error "Refusing relative path: ${path} (${context})"; return 1; }

    # No traversal sequences
    case "$path" in
        *..*) error "Refusing path containing '..': ${path} (${context})"; return 1 ;;
    esac

    # No null bytes. Bash variable values and command arguments cannot contain
    # NUL bytes, so this cannot be triggered through normal invocation. Kept
    # as a documented defensive assertion with no active pattern (an active
    # pattern would risk false positives).
    :

    # Must not be under a protected prefix
    if is_under_protected "$path"; then
        error "Refusing protected path: ${path} (${context})"
        return 1
    fi

    # Root and mount roots may not be deleted directly
    if is_exact_protected "$path"; then
        error "Refusing mount-root deletion: ${path} (${context})"
        return 1
    fi

    return 0
}

# Check whether a path is under a protected *prefix* (e.g. /etc, /boot).
is_under_protected() {
    local target="$1"
    local protected prefix
    while IFS= read -r protected; do
        [[ -z "$protected" ]] && continue
        prefix="${protected%/}"
        [[ "$target" == "$prefix" || "$target" == "${prefix}/"* ]] && return 0
    done < <(get_prefix_protected_paths)
    return 1
}

# Exact-match protection: the root directory "/" and mounted filesystem roots.
is_exact_protected() {
    local target="$1"
    local protected
    [[ "$target" == "/" ]] && return 0
    [[ "$target" == "/boot" || "$target" == "/boot/efi" ]] && return 0
    while IFS= read -r protected; do
        [[ -z "$protected" ]] && continue
        [[ "$target" == "${protected%/}" ]] && return 0
    done < <(get_exact_protected_paths)
    return 1
}

# Prefix-protected paths (built-ins strengthen safety; config can add more).
get_prefix_protected_paths() {
    local builtins=(
        /boot /boot/efi /etc /proc /sys /dev /run /bin /sbin /lib /lib64
        /var/lib/dpkg /var/lib/apt /var/cache/apt/archives.lock
        /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend
        "${HOME}/.ssh" "${HOME}/.gnupg" "${HOME}/.pki"
    )
    local p
    for p in "${builtins[@]}"; do echo "$p"; done
    local configured
    configured="$(config_get_list "protected_paths" "protection" 2>/dev/null)" || true
    # Read newline-separated config paths safely; do not use `for p in
    # $configured` because unquoted word-splitting breaks paths containing
    # spaces and is fragile under a leaked IFS.
    while IFS= read -r p; do
        [[ -n "$p" ]] && echo "$p"
    done <<< "$configured"
}

# Exact-only protected paths: root and every mounted filesystem root.
get_exact_protected_paths() {
    local mnt
    while IFS= read -r mnt; do
        [[ -n "$mnt" ]] && echo "$mnt"
    done < <(list_mount_points 2>/dev/null) || true
}

# ---------------------------------------------------------------------------
# Symlink / mount / TOCTOU pre-execution revalidation
# ---------------------------------------------------------------------------
# Revalidate a target immediately before a destructive action:
#   - must exist (or be a symlink we explicitly handle)
#   - must not be a symlink (we never follow symlinks during cleanup)
#   - must not be on a pseudo-filesystem or unexpected mount
#   - must still be under an allowed root
# Returns 0 if safe to proceed, 1 if it should be skipped.
revalidate_target() {
    local target="$1"
    local context="${2:-cleanup}"

    [[ -e "$target" || -L "$target" ]] || {
        warn "Target no longer exists, skipping: ${target} (${context})"
        return 1
    }

    # Never follow / act on symlinks during cleanup
    if [[ -L "$target" ]]; then
        warn "Target is a symbolic link, skipping (never follow symlinks): ${target} (${context})"
        return 1
    fi

    # Must be a regular file or directory
    if [[ ! -f "$target" && ! -d "$target" ]]; then
        warn "Target is not a regular file/directory, skipping: ${target} (${context})"
        return 1
    fi

    # Must not be under a protected path (re-check; mounts may have changed)
    if is_under_protected "$target"; then
        error "Target is protected, aborting action: ${target} (${context})"
        return 1
    fi

    # Root and mount roots may not be deleted directly
    if is_exact_protected "$target"; then
        error "Target is a mount root, aborting action: ${target} (${context})"
        return 1
    fi

    # Must not reside on a pseudo-filesystem
    local fs
    fs="$(path_filesystem "$target" 2>/dev/null)"
    case "$fs" in
        proc|sysfs|devtmpfs|tmpfs|squashfs|ramfs|rootfs|efivarfs|pstore|debugfs|tracefs|fusectl|configfs|bpf|binfmt_misc|nsfs|hugetlbfs|mqueue|devpts|fuse.portal|gvfsd-fuse|portal)
            warn "Target on pseudo/special filesystem '${fs}', skipping: ${target} (${context})"
            return 1
            ;;
    esac

    # Mount boundary: the target's mount must be an allowed, local, non-remote mount
    local mnt_target
    mnt_target="$(findmnt -n -o TARGET --target "$target" 2>/dev/null | head -n1)"
    if [[ -n "$mnt_target" ]]; then
        local fstype opts
        fstype="$(findmnt -n -o FSTYPE --target "$mnt_target" 2>/dev/null)"
        opts="$(findmnt -n -o OPTIONS --target "$mnt_target" 2>/dev/null)"
        # Exclude remote/network filesystems by default
        case "$fstype" in
            nfs|nfs4|cifs|sshfs|smbfs|ftpfs|davfs|fuse.sshfs|fuse.gvfsd-fuse)
                warn "Target on remote/network filesystem '${fstype}', skipping: ${target} (${context})"
                return 1
                ;;
        esac
        # Exclude removable by default unless explicitly allowed
        case "$opts" in
            *removable*|*noauto*)
                warn "Target on removable mount '${mnt_target}', skipping: ${target} (${context})"
                return 1
                ;;
        esac
    fi

    return 0
}

# ---------------------------------------------------------------------------
# Protected-path enforcement for an entire action
# ---------------------------------------------------------------------------
action_is_safe() {
    local target="$1"
    local context="${2:-cleanup}"
    validate_path_safe "$target" "$context" || return 1
    return 0
}

# ---------------------------------------------------------------------------
# Privilege check: refuse to run whole script as root for convenience
# ---------------------------------------------------------------------------
require_non_root_for_user_ops() {
    # User-space modules must not require the whole script to run as root.
    # Privileged operations use sudo per-command instead. Refuse to continue
    # when invoked as root so the blast radius of any bug is limited.
    if [[ $EUID -eq 0 ]]; then
        error "Refusing to run as root. Run as a normal user; privileged operations use per-command sudo."
        return 1
    fi
    return 0
}
