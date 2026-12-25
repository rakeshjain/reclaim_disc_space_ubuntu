#!/usr/bin/env bash
#
# modules/snap.sh — Snap packages module
#
# Removes disabled historical revisions only via `snap remove --revision`.
# Cleans the snap download cache. Snapshots and application data are
# high-risk and require explicit approval. Preserves active revisions.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

snap_discover() {
    step "Snap: discovering snap cleanup opportunities..."

    command_exists snap || { info "  snap not installed; skipping."; return 0; }

    local snap_cache_size snapd_size
    snap_cache_size="$(snap_cache_size)"
    snapd_size="$(snapd_size)"

    info "  /var/lib/snapd/cache: $(human_readable "$snap_cache_size")"
    info "  /var/lib/snapd total: $(human_readable "$snapd_size")"

    # Disabled revisions via `snap list --all`
    local disabled_revisions=""
    disabled_revisions="$(snap list --all 2>/dev/null | awk '/disabled/{print $1, $3}' || true)"
    local disabled_count=0
    if [[ -n "$disabled_revisions" ]]; then
        disabled_count="$(echo "$disabled_revisions" | grep -c . || echo 0)"
    fi
    disabled_count="${disabled_count//[^0-9]/}"
    disabled_count="${disabled_count:-0}"
    info "  Disabled snap revisions: ${disabled_count}"

    # L2: remove disabled revisions via supported snap command
    if [[ -n "$disabled_revisions" ]]; then
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            local name rev
            name="$(echo "$line" | awk '{print $1}')"
            rev="$(echo "$line" | awk '{print $2}')"
            add_action "snap" "snap_remove_disabled_revision" "${name}@${rev}" 0 \
                "L2" "manual" \
                "Remove disabled revision ${rev} of snap ${name} via 'snap remove --revision'." \
                "That revision can no longer be rolled back to; active revision preserved." \
                "no" "yes" "$(path_filesystem /var/lib/snapd 2>/dev/null || echo unknown)"
        done <<< "$disabled_revisions"
    fi

    # L2: snap download cache
    add_action "snap" "snap_clean_cache" "/var/lib/snapd/cache" "$snap_cache_size" \
        "L2" "category" \
        "Clear the snap download cache (/var/lib/snapd/cache/*)." \
        "Downloaded snaps must be re-fetched on next install/refresh." \
        "yes" "yes" "$(path_filesystem /var/lib/snapd/cache 2>/dev/null || echo unknown)"

    # L3: snapshots (report-only by default, explicit approval)
    local snapshots_size
    snapshots_size="$(dir_size /var/lib/snapd/snapshots 2>/dev/null || echo 0)"
    snapshots_size="${snapshots_size//[^0-9]/}"
    snapshots_size="${snapshots_size:-0}"
    if (( snapshots_size > 0 )); then
        add_action "snap" "snap_clean_cache" "/var/lib/snapd/snapshots" "$snapshots_size" \
            "L3" "manual" \
            "Remove snapshots (application state backups). Report-only unless explicitly approved." \
            "Irreversible loss of application state; cannot be restored." \
            "no" "no" "$(path_filesystem /var/lib/snapd/snapshots 2>/dev/null || echo unknown)"
    fi

    success "Snap discovery complete."
}

snap_execute() {
    local op="$1" target="$2"

    case "$op" in
        snap_remove_disabled_revision)
            # target format: name@revision
            local name="${target%@*}" revision="${target#*@}"
            [[ "$name" == "$target" || "$revision" == "$target" ]] && { error "Invalid snap target: ${target}"; return 1; }
            exec_cmd "$target" snap remove "$name" --revision="$revision"
            ;;
        snap_clean_cache)
            # Never remove snapshots by default here; L3 handled with explicit approval at a higher level.
            case "$target" in
                /var/lib/snapd/cache)
                    exec_cmd "$target" rm -f /var/lib/snapd/cache/*
                    ;;
                /var/lib/snapd/snapshots)
                    warn "Snapshots removal requires explicit user action (report-only by default)."
                    return 0
                    ;;
            esac
            ;;
        *)
            error "Unknown snap operation: ${op}"; return 1
            ;;
    esac
}

MODULE_SNAP_DISCOVER="snap_discover"
MODULE_SNAP_EXECUTE="snap_execute"
