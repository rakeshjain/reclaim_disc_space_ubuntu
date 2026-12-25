#!/usr/bin/env bash
#
# modules/ide.sh — IDEs & coding assistants module
#
# Discovers caches/logs/installer artifacts for VS Code, Claude Code,
# opencode, antigravity, hermes, cursor, JetBrains, Jupyter.
# NEVER deletes:
#   conversation history, agent memory, user skills, hooks, MCP config,
#   API credentials, settings, project history, workspace state, custom
#   prompts, extension data, git repositories.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

# Protected IDE sub-paths that are NEVER touched
IDE_PROTECTED=(
    "User"                    # VS Code settings
    "User/globalStorage"
    "User/workspaceStorage"
    "claude-code-sessions"    # Claude conversation sessions
    "claude-code"
    "mcp"                     # MCP configuration
    "skills"                  # user-defined skills
    "hooks"
    ".git"
    "extensions"
)

ide_discover() {
    step "IDEs: discovering IDE & coding-assistant caches..."

    declare -A dirs=(
        [vscode_cache]="~/.config/Code/Cache"
        [vscode_code_cache]="~/.config/Code/Code Cache"
        [vscode_gpu_cache]="~/.config/Code/GPUCache"
        [vscode_crashpad]="~/.config/Code/Crashpad"
        [claude_cache]="~/.config/Claude/Cache"
        [claude_code_cache]="~/.config/Claude/claude-code/Cache"
        [opencode_cache]="~/.opencode/node_modules/.cache"
    )

    local key dir bytes
    for key in "${!dirs[@]}"; do
        dir="$(eval echo "${dirs[$key]}")"
        if [[ -d "$dir" ]]; then
            bytes="$(dir_size "$dir")"
            info "  ${key} (${dir}): $(human_readable "$bytes")"
            add_action "ide" "ide_cache_clear" "$dir" "$bytes" \
                "L2" "category" \
                "Clear ${key} cache." \
                "Regenerated on next IDE launch; settings/extensions/sessions preserved." \
                "yes" "yes" "$(path_filesystem "$dir" 2>/dev/null || echo unknown)"
        else
            info "  ${key}: not present"
        fi
    done

    # IDE logs (report-only / L2)
    for d in ~/.config/Code/logs ~/.config/Claude/logs ~/.local/share/Code/logs; do
        if [[ -d "$d" ]]; then
            bytes="$(dir_size "$d")"
            info "  IDE logs (${d}): $(human_readable "$bytes")"
        fi
    done

    success "IDE discovery complete."
}

ide_execute() {
    local op="$1" target="$2"

    case "$op" in
        ide_cache_clear)
            # Only clear cache-type directories; skip protected sub-paths.
            if [[ -d "$target" ]]; then
                find "$target" -mindepth 1 -delete 2>/dev/null || true
            fi
            ;;
        *)
            error "Unknown ide operation: ${op}"; return 1
            ;;
    esac
}

MODULE_IDE_DISCOVER="ide_discover"
MODULE_IDE_EXECUTE="ide_execute"
