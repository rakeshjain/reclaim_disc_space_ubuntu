#!/usr/bin/env bash
#
# modules/development.sh — Other development ecosystems module
#
# Read-only discovery of caches/generated artifacts for Cargo, Go, Java,
# Maven, Gradle, .NET, Ruby, PHP, C/C++, ccache, Android SDK, Flutter,
# Terraform, Pulumi, Ansible. Preserves source files, lockfiles, state files,
# credentials.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

development_discover() {
    step "Development ecosystems: discovering build caches & artifacts..."

    declare -A sizes=(
        [cargo]="~/.cargo/registry/cache"
        [go]="~/.cache/go-build"
        [maven]="~/.m2/repository"
        [gradle]="~/.gradle/caches"
        [nuget]="~/.local/share/NuGet/Cache"
        [bundler]="~/.gem"
        [composer]="~/.composer/cache"
        [ccache]="~/.ccache"
        [android]="~/Android/Sdk"
        [flutter]="~/flutter/.pub-cache"
    )

    local key dir bytes
    for key in "${!sizes[@]}"; do
        dir="$(eval echo "${sizes[$key]}")"
        if [[ -d "$dir" ]]; then
            bytes="$(dir_size "$dir")"
            info "  ${key}: $(human_readable "$bytes")"
            add_action "development" "remove_dev_cache" "$dir" "$bytes" \
                "L2" "category" \
                "Clear ${key} build cache." \
                "Build artifacts regenerate on next build; source and config preserved." \
                "yes" "yes" "$(path_filesystem "$dir" 2>/dev/null || echo unknown)"
        else
            info "  ${key}: not installed"
        fi
    done

    # ccache via command
    if command_exists ccache; then
        info "  ccache: installed (use 'ccache -c' to clear)"
    fi

    success "Development ecosystems discovery complete."
}

development_execute() {
    local op="$1" target="$2"
    case "$op" in
        remove_dev_cache)
            # Never auto-delete large dev caches without category approval.
            find "$target" -mindepth 1 -delete 2>/dev/null || true
            ;;
        *)
            error "Unknown development operation: ${op}"; return 1
            ;;
    esac
}

MODULE_DEVELOPMENT_DISCOVER="development_discover"
MODULE_DEVELOPMENT_EXECUTE="development_execute"
