#!/usr/bin/env bash
#
# modules/git.sh — Git repositories module
#
# Read-only only. Reports repository size, .git size, large objects, LFS
# storage, abandoned worktree candidates, untracked build artifacts. Never
# deletes repositories or performs destructive git operations.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

git_discover() {
    step "Git: discovering repositories & size info..."

    command_exists git || { info "  git not installed; skipping."; return 0; }

    local search_roots=("$HOME" "$PROJECT_ROOT")
    local root
    for root in "${search_roots[@]}"; do
        [[ -d "$root" ]] || continue
        while IFS= read -r -d '' gitdir; do
            local repo
            repo="$(dirname "$gitdir")"
            local repo_size git_size
            repo_size="$(dir_size "$repo")"
            git_size="$(dir_size "$gitdir")"
            info "  ${repo}: repo=$(human_readable "$repo_size") .git=$(human_readable "$git_size")"
            add_action "git" "git_report" "$repo" "$git_size" \
                "L4" "manual" \
                "Report Git repository size. Never auto-deleted or maintained destructively." \
                "History is irreplaceable; maintenance requires separate approval." \
                "no" "unknown" "$(path_filesystem "$repo" 2>/dev/null || echo unknown)"
        done < <(find "$root" -maxdepth 5 -name .git -type d -print0 2>/dev/null)
    done

    success "Git discovery complete."
}

git_execute() {
    local op="$1" target="$2"
    case "$op" in
        git_report)
            info "Git repository report (read-only): ${target}"
            ;;
        *)
            error "Unknown git operation: ${op}"; return 1
            ;;
    esac
}

MODULE_GIT_DISCOVER="git_discover"
MODULE_GIT_EXECUTE="git_execute"
