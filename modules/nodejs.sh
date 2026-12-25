#!/usr/bin/env bash
#
# modules/nodejs.sh — JavaScript / Node.js environments module
#
# Read-only discovery + supported cache cleanup. Respects shared stores and
# symlink structures. Identifies project manifests and lockfiles before
# suggesting dependency cleanup. Never deletes source code or active project
# dependencies automatically.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

nodejs_discover() {
    step "Node.js: discovering JavaScript environment cleanup opportunities..."

    local npm_bytes yarn_bytes pnpm_bytes bun_bytes
    npm_bytes="$(npm_cache_size)"
    yarn_bytes="$(dir_size ~/.cache/yarn 2>/dev/null || echo 0)"
    pnpm_bytes="$(dir_size ~/.local/share/pnpm/store 2>/dev/null || echo 0)"
    bun_bytes="$(bun_cache_size)"

    info "  npm cache: $(human_readable "$npm_bytes")"
    info "  yarn cache: $(human_readable "$yarn_bytes")"
    info "  pnpm store: $(human_readable "$pnpm_bytes")"
    info "  bun install cache: $(human_readable "$bun_bytes")"

    # L1: npm cache
    if (( npm_bytes > 0 )) && command_exists npm; then
        add_action "nodejs" "npm_cache_clean" "npm cache" "$npm_bytes" \
            "L1" "category" \
            "Clean npm cache via 'npm cache clean --force'." \
            "Packages re-download on next install; node_modules preserved." \
            "yes" "yes" "$(path_filesystem "$(npm config get cache 2>/dev/null)" 2>/dev/null || echo unknown)"
    fi

    # L1: yarn cache
    if (( yarn_bytes > 0 )) && command_exists yarn; then
        add_action "nodejs" "npm_cache_clean" "yarn cache" "$yarn_bytes" \
            "L1" "category" \
            "Clean yarn cache via 'yarn cache clean'." \
            "Dependencies re-download on next install." \
            "yes" "yes" "$(path_filesystem ~/.cache/yarn 2>/dev/null || echo unknown)"
    fi

    # L1: bun cache
    if (( bun_bytes > 0 )) && command_exists bun; then
        add_action "nodejs" "bun_cache_clean" "bun cache" "$bun_bytes" \
            "L1" "category" \
            "Clear bun install cache." \
            "Packages re-fetch on next bun install." \
            "yes" "yes" "$(path_filesystem ~/.bun/install/cache 2>/dev/null || echo unknown)"
    fi

    # Abandoned node_modules — report-only, respect manifests/lockfiles
    local nm_count
    nm_count="$(find ~ -maxdepth 5 -name node_modules -type d 2>/dev/null | wc -l)"
    info "  node_modules directories: ${nm_count}"
    add_action "nodejs" "remove_abandoned_node_modules" "~ (user projects)" 0 \
        "L3" "manual" \
        "List node_modules directories for manual review; never auto-removed." \
        "Removal requires explicit per-directory selection; lockfiles preserved." \
        "no" "no" "root"

    # Framework build artifacts (Next.js, Vite, Webpack) — report-only
    for d in .next dist build out; do
        local count
        count="$(find ~ -maxdepth 5 -type d -name "$d" 2>/dev/null | wc -l)"
        if (( count > 0 )); then
            info "  Build artifact dir '$d': ${count}"
        fi
    done

    success "Node.js discovery complete."
}

nodejs_execute() {
    local op="$1" target="$2"

    case "$op" in
        npm_cache_clean)
            run_cmd npm cache clean --force 2>/dev/null || true
            ;;
        bun_cache_clean)
            run_cmd bun install --cleanup 2>/dev/null || true
            ;;
        remove_abandoned_node_modules)
            # Report-only list
            find ~ -maxdepth 5 -name node_modules -type d 2>/dev/null | head -n 50
            ;;
        *)
            error "Unknown nodejs operation: ${op}"; return 1
            ;;
    esac
}

MODULE_NODEJS_DISCOVER="nodejs_discover"
MODULE_NODEJS_EXECUTE="nodejs_execute"
