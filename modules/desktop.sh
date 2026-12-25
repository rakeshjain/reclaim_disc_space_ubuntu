#!/usr/bin/env bash
#
# modules/desktop.sh — Desktop & user caches module
#
# Cleans disposable caches only. NEVER deletes:
#   browser profiles, bookmarks, saved passwords, cookies/auth sessions,
#   extensions, preferences, offline documents, application state.
# Detects running applications and skips cleanup where necessary.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

desktop_discover() {
    step "Desktop: discovering desktop & user cache opportunities..."

    # Thumbnails
    local thumb_bytes
    thumb_bytes="$(dir_size ~/.cache/thumbnails 2>/dev/null || echo 0)"
    thumb_bytes=$(( thumb_bytes + $(dir_size ~/.thumbnails 2>/dev/null || echo 0) ))
    info "  Thumbnails: $(human_readable "$thumb_bytes")"

    # Font cache
    local font_bytes
    font_bytes="$(dir_size ~/.cache/fontconfig 2>/dev/null || echo 0)"
    info "  Font cache: $(human_readable "$font_bytes")"

    # Mesa shader cache
    local mesa_bytes
    mesa_bytes="$(dir_size ~/.cache/mesa_shader_cache 2>/dev/null || echo 0)"
    info "  Mesa shader cache: $(human_readable "$mesa_bytes")"

    # Browser caches (cache only — never profiles)
    local browser_cache_bytes=0
    for d in \
        ~/.cache/google-chrome \
        ~/.cache/chromium \
        ~/.cache/mozilla/firefox \
        ~/.cache/BraveSoftware/Brave-Browser \
        ~/.cache/microsoft-edge; do
        if [[ -d "$d" ]]; then
            local s
            s="$(dir_size "$d")"
            browser_cache_bytes=$(( browser_cache_bytes + s ))
            info "  Browser cache ${d}: $(human_readable "$s")"
        fi
    done
    info "  Browser caches total: $(human_readable "$browser_cache_bytes")"

    # Electron / app caches (generic, report-only)
    local electron_bytes
    electron_bytes="$(dir_size ~/.cache/Electron 2>/dev/null || echo 0)"
    info "  Electron cache: $(human_readable "$electron_bytes")"

    # L1: thumbnails
    if (( thumb_bytes > 0 )); then
        add_action "desktop" "thumbnail_clear" "~/.cache/thumbnails" "$thumb_bytes" \
            "L1" "category" \
            "Remove thumbnail cache." \
            "Thumbnails regenerate on demand; no user data affected." \
            "yes" "yes" "$(path_filesystem ~/.cache/thumbnails 2>/dev/null || echo unknown)"
    fi

    # L1: font cache
    if (( font_bytes > 0 )); then
        add_action "desktop" "font_cache_clear" "~/.cache/fontconfig" "$font_bytes" \
            "L1" "category" \
            "Clear fontconfig cache." \
            "Regenerated automatically by applications." \
            "yes" "yes" "$(path_filesystem ~/.cache/fontconfig 2>/dev/null || echo unknown)"
    fi

    # L1: mesa shader cache
    if (( mesa_bytes > 0 )); then
        add_action "desktop" "mesa_shader_cache_clear" "~/.cache/mesa_shader_cache" "$mesa_bytes" \
            "L1" "category" \
            "Clear Mesa shader cache." \
            "Shaders recompile on next GPU use; minor first-run slowdown." \
            "yes" "yes" "$(path_filesystem ~/.cache/mesa_shader_cache 2>/dev/null || echo unknown)"
    fi

    # L2: browser caches (cache only, skip if browser running)
    if (( browser_cache_bytes > 0 )); then
        add_action "desktop" "browser_cache_clear" "browser caches" "$browser_cache_bytes" \
            "L2" "category" \
            "Clear browser disk caches (NOT profiles, bookmarks, passwords, or preferences)." \
            "Pages re-download resources on next visit; browsing history preserved." \
            "no" "yes" "$(path_filesystem ~/.cache 2>/dev/null || echo unknown)"
    fi

    # L2: electron cache
    if (( electron_bytes > 0 )); then
        add_action "desktop" "browser_cache_clear" "~/.cache/Electron" "$electron_bytes" \
            "L2" "category" \
            "Clear Electron application cache." \
            "Regenerated on next app launch." \
            "no" "yes" "$(path_filesystem ~/.cache/Electron 2>/dev/null || echo unknown)"
    fi

    success "Desktop discovery complete."
}

# Check if any browser process is running (skip cleanup if so)
browser_running() {
    local browser
    for browser in chrome chromium firefox brave edge; do
        if pgrep -x "$browser" >/dev/null 2>&1; then
            return 0
        fi
    done
    return 1
}

desktop_execute() {
    local op="$1" target="$2"

    case "$op" in
        thumbnail_clear)
            if browser_running; then warn "Browser running; skipping thumbnail clear."; return 0; fi
            find ~/.cache/thumbnails -mindepth 1 -delete 2>/dev/null || true
            find ~/.thumbnails -mindepth 1 -delete 2>/dev/null || true
            ;;
        font_cache_clear)
            find ~/.cache/fontconfig -mindepth 1 -delete 2>/dev/null || true
            ;;
        mesa_shader_cache_clear)
            find ~/.cache/mesa_shader_cache -mindepth 1 -delete 2>/dev/null || true
            ;;
        browser_cache_clear)
            if browser_running; then warn "Browser running; skipping browser cache clear."; return 0; fi
            # Only clear cache subdirectories, never profiles or data
            for d in ~/.cache/google-chrome ~/.cache/chromium \
                     ~/.cache/mozilla/firefox ~/.cache/BraveSoftware/Brave-Browser \
                     ~/.cache/microsoft-edge ~/.cache/Electron; do
                if [[ -d "$d" ]]; then
                    # Remove only Cache / Code Cache / GPUCache style dirs, never Default/Profiles
                    find "$d" -type d \( -name 'Cache' -o -name 'Code Cache' -o -name 'GPUCache' \
                                      -o -name 'DawnGraphiteCache' -o -name 'DawnWebGPUCache' \
                                      -o -name 'ShaderCache' \) -mindepth 1 -exec rm -rf {} + 2>/dev/null || true
                fi
            done
            ;;
        *)
            error "Unknown desktop operation: ${op}"; return 1
            ;;
    esac
}

MODULE_DESKTOP_DISCOVER="desktop_discover"
MODULE_DESKTOP_EXECUTE="desktop_execute"
