#!/usr/bin/env bash
#
# modules/python.sh — Python development environments module
#
# Read-only discovery + supported cache cleanup. For uv, understands cache
# linkage and installation modes before proposing cleanup. Never removes
# virtual environments automatically merely because they haven't been used.
# Preserves active interpreters, project lockfiles, and dependencies.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

python_discover() {
    step "Python: discovering Python environment cleanup opportunities..."

    local pip_bytes uv_bytes poetry_bytes
    pip_bytes="$(pip_cache_size)"
    uv_bytes="$(uv_cache_size)"
    poetry_bytes="$(dir_size ~/.cache/pypoetry 2>/dev/null || echo 0)"

    info "  pip cache: $(human_readable "$pip_bytes")"
    info "  uv cache: $(human_readable "$uv_bytes")"
    info "  poetry cache: $(human_readable "$poetry_bytes")"

    # L1: pip cache
    if (( pip_bytes > 0 )) && command_exists pip; then
        add_action "python" "pip_cache_purge" "pip cache" "$pip_bytes" \
            "L1" "category" \
            "Purge pip download/wheel cache via 'pip cache purge'." \
            "Packages re-download on next install; no installed packages affected." \
            "yes" "yes" "$(path_filesystem ~/.cache/pip 2>/dev/null || echo unknown)"
    fi

    # L1: uv cache
    if (( uv_bytes > 0 )) && command_exists uv; then
        add_action "python" "uv_cache_purge" "uv cache" "$uv_bytes" \
            "L1" "category" \
            "Prune uv cache via 'uv cache prune'." \
            "Downloaded wheels re-fetch on next uv install; safe to prune." \
            "yes" "yes" "$(path_filesystem ~/.cache/uv 2>/dev/null || echo unknown)"
    fi

    # L1: poetry cache
    if (( poetry_bytes > 0 )) && command_exists poetry; then
        add_action "python" "poetry_cache_purge" "poetry cache" "$poetry_bytes" \
            "L1" "category" \
            "Clear poetry cache via 'poetry cache clear --all'." \
            "Distributions re-download on next install." \
            "yes" "yes" "$(path_filesystem ~/.cache/pypoetry 2>/dev/null || echo unknown)"
    fi

    # Python bytecode caches (__pycache__) — report-only in user projects, not auto
    local pyc_count pyc_bytes
    pyc_count="$(find ~ -name __pycache__ -type d 2>/dev/null | wc -l)"
    info "  __pycache__ directories: ${pyc_count}"
    if (( pyc_count > 0 )); then
        add_action "python" "remove_pycache" "~ (user projects)" 0 \
            "L2" "category" \
            "Remove __pycache__ directories in user projects (report-only by default)." \
            "Bytecode regenerates on next Python run; never removes source code." \
            "yes" "yes" "root"
    fi

    # Abandoned virtual environments — NEVER auto-remove by age alone; report-only
    local venv_count
    venv_count="$(find ~ -maxdepth 5 -name pyvenv.cfg -type f 2>/dev/null | wc -l)"
    info "  Virtual environments found: ${venv_count}"
    add_action "python" "remove_abandoned_venv" "~ (user venvs)" 0 \
        "L3" "manual" \
        "List potential abandoned virtual environments for manual review." \
        "Never auto-removed; removal requires explicit per-environment selection." \
        "no" "no" "root"

    success "Python discovery complete."
}

python_execute() {
    local op="$1" target="$2"

    case "$op" in
        pip_cache_purge)
            run_cmd pip cache purge 2>/dev/null || true
            ;;
        uv_cache_purge)
            run_cmd uv cache prune 2>/dev/null || true
            ;;
        poetry_cache_purge)
            run_cmd poetry cache clear --all 2>/dev/null || true
            ;;
        remove_pycache)
            # Report-only: find and list, do not delete automatically
            find ~ -name __pycache__ -type d 2>/dev/null | head -n 50
            ;;
        remove_abandoned_venv)
            # Report-only list
            find ~ -maxdepth 5 -name pyvenv.cfg -type f 2>/dev/null | head -n 50
            ;;
        *)
            error "Unknown python operation: ${op}"; return 1
            ;;
    esac
}

MODULE_PYTHON_DISCOVER="python_discover"
MODULE_PYTHON_EXECUTE="python_execute"
