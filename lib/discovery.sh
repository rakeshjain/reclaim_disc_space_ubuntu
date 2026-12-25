#!/usr/bin/env bash
#
# lib/discovery.sh — Read-only system discovery for ubuntu-deep-clean.sh
#
# Discusses the environment and determines which cleanup modules are
# applicable. All functions are read-only: they only inspect the system.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
fi

# ---------------------------------------------------------------------------
# Environment discovery (read-only)
# ---------------------------------------------------------------------------

discover_os() {
    info "Discovering operating system..."
    if command_exists lsb_release; then
        lsb_release -a 2>/dev/null | sed 's/^/  /'
    else
        cat /etc/os-release 2>/dev/null | sed 's/^/  /'
    fi
    info "Kernel: $(uname -r)  Architecture: $(uname -m)  Bash: ${BASH_VERSION}"
}

discover_hardware() {
    info "Discovering hardware..."
    info "CPU: $(lscpu 2>/dev/null | grep -m1 'Model name' | cut -d: -f2- | sed 's/^ *//')"
    info "RAM: $(free -h 2>/dev/null | grep -m1 'Mem:' | awk '{print $2}')  Swap: $(free -h 2>/dev/null | grep -m1 'Swap:' | awk '{print $2}')"
}

discover_filesystems() {
    info "Discovering filesystems and mount points..."
    df -hT 2>/dev/null | sed 's/^/  /'
    info "Inode usage:"
    df -i 2>/dev/null | sed 's/^/  /'
}

discover_block_devices() {
    info "Discovering block devices..."
    lsblk 2>/dev/null | sed 's/^/  /'
}

discover_package_managers() {
    info "Discovering package managers..."
    for cmd in apt apt-get dpkg snap flatpak docker podman uv pip poetry pipenv conda mamba npm yarn pnpm bun corepack; do
        if command_exists "$cmd"; then
            info "  available: ${cmd}"
        fi
    done
}

discover_development_tools() {
    info "Discovering development tools..."
    for cmd in gcc g++ go rustc cargo java mvn gradle dotnet ruby php cmake ccache node bun terraform pulumi ansible; do
        if command_exists "$cmd"; then
            info "  available: ${cmd}"
        fi
    done
}

discover_containers() {
    info "Discovering container runtimes..."
    for cmd in docker podman containerd ctr kubectl minikube; do
        if command_exists "$cmd"; then
            info "  available: ${cmd}"
        fi
    done
    if command_exists docker && docker info >/dev/null 2>&1; then
        info "  docker daemon: running"
    elif command_exists docker; then
        info "  docker daemon: not running"
    fi
}

discover_ai_ml() {
    info "Discovering AI/ML frameworks..."
    for cmd in ollama python; do
        if command_exists "$cmd"; then info "  available: ${cmd}"; fi
    done
    for dir in ~/.cache/huggingface ~/.ollama ~/.local/share/ovmf; do
        if [[ -d "$dir" ]]; then info "  dir: ${dir}"; fi
    done
}

discover_ides() {
    info "Discovering IDEs / coding assistants..."
    for dir in ~/.config/Code ~/.config/Claude ~/.config/Cursor ~/.config/windsurf \
               ~/.local/share/Code ~/.local/share/Claude ~/.local/share/Cursor \
               ~/.antigravitycli ~/.hermes ~/.opencode ~/.opencodereview; do
        if [[ -d "$dir" ]]; then
            local size
            size="$(du -sh "$dir" 2>/dev/null | awk '{print $1}')"
            info "  ${dir} (${size})"
        fi
    done
}

discover_git_repos() {
    info "Discovering Git repositories (shallow, home scope)..."
    find ~ -maxdepth 4 -name .git -type d 2>/dev/null | sed 's#/\.git$##' | sed 's/^/  /' | head -n 50
}

discover_running_services() {
    info "Discovering running services..."
    systemctl list-units --type=service --state=running 2>/dev/null | head -n 40 | sed 's/^/  /'
}

# ---------------------------------------------------------------------------
# Disk usage per filesystem
# ---------------------------------------------------------------------------

filesystem_usage() {
    info "Filesystem usage summary:"
    df --output=source,fstype,size,used,avail,pcent,target 2>/dev/null | sed 's/^/  /'
}

# ---------------------------------------------------------------------------
# Cache / storage discovery per category (read-only size estimates)
# ---------------------------------------------------------------------------

dir_size() {
    local target="$1"
    [[ -d "$target" ]] || { echo 0; return; }
    du -sb "$target" 2>/dev/null | awk '{print $1}' || echo 0
}

apt_cache_size() {
    echo "$(dir_size /var/cache/apt/archives)"
}

apt_lists_size() {
    echo "$(dir_size /var/lib/apt/lists)"
}

journal_size() {
    journalctl --disk-usage 2>/dev/null | awk '{print $NF}' || echo 0
}

logs_size() {
    echo "$(dir_size /var/log)"
}

snap_cache_size() {
    echo "$(dir_size /var/lib/snapd/cache)"
}

snapd_size() {
    echo "$(dir_size /var/lib/snapd)"
}

npm_cache_size() {
    local c
    c="$(npm config get cache 2>/dev/null)"
    [[ -n "$c" && -d "$c" ]] && echo "$(dir_size "$c")" || echo 0
}

uv_cache_size() {
    echo "$(dir_size ~/.cache/uv)"
}

pip_cache_size() {
    echo "$(dir_size ~/.cache/pip)"
}

bun_cache_size() {
    echo "$(dir_size ~/.bun/install/cache)"
}

home_cache_size() {
    echo "$(dir_size ~/.cache)"
}

home_local_size() {
    echo "$(dir_size ~/.local)"
}

# ---------------------------------------------------------------------------
# Module applicability
# ---------------------------------------------------------------------------

module_available() {
    # Returns 0 if a module's primary tool is installed
    case "$1" in
        apt)    command_exists apt || command_exists apt-get || command_exists dpkg ;;
        kernels) command_exists dpkg ;;
        logs)   true ;;  # always applicable
        temporary) true ;;
        snap)   command_exists snap ;;
        flatpak) command_exists flatpak ;;
        desktop) true ;;
        docker) command_exists docker || command_exists podman || command_exists containerd ;;
        python) command_exists uv || command_exists pip || command_exists python3 ;;
        nodejs) command_exists npm || command_exists yarn || command_exists pnpm || command_exists bun ;;
        development) true ;;  # gcc/cmake/etc may exist
        ide)    true ;;
        ai-models) true ;;
        git)    command_exists git ;;
        duplicates) command_exists sha256sum || command_exists shasum ;;
        large-files) true ;;
        orphaned-data) true ;;
        snapshots) true ;;
        open-files) command_exists lsof ;;
        *) false ;;
    esac
}

# ---------------------------------------------------------------------------
# Full environment assessment (prints a structured report)
# ---------------------------------------------------------------------------

run_full_assessment() {
    header "ENVIRONMENT ASSESSMENT"
    discover_os
    echo
    discover_hardware
    echo
    discover_filesystems
    echo
    discover_block_devices
    echo
    filesystem_usage
    echo
    discover_package_managers
    echo
    discover_development_tools
    echo
    discover_containers
    echo
    discover_ai_ml
    echo
    discover_ides
    echo
    discover_git_repos
    echo
    discover_running_services

    header "STORAGE DISCOVERY (read-only estimates)"
    printf '  %-28s %s\n' "APT cache (archives):" "$(human_readable "$(apt_cache_size)")"
    printf '  %-28s %s\n' "APT package lists:" "$(human_readable "$(apt_lists_size)")"
    printf '  %-28s %s\n' "Systemd journal:" "$(human_readable "$(journal_size)")"
    printf '  %-28s %s\n' "System logs (/var/log):" "$(human_readable "$(logs_size)")"
    printf '  %-28s %s\n' "Snap cache:" "$(human_readable "$(snap_cache_size)")"
    printf '  %-28s %s\n' "Snapd total:" "$(human_readable "$(snapd_size)")"
    printf '  %-28s %s\n' "npm cache:" "$(human_readable "$(npm_cache_size)")"
    printf '  %-28s %s\n' "uv cache:" "$(human_readable "$(uv_cache_size)")"
    printf '  %-28s %s\n' "pip cache:" "$(human_readable "$(pip_cache_size)")"
    printf '  %-28s %s\n' "bun cache:" "$(human_readable "$(bun_cache_size)")"
    printf '  %-28s %s\n' "~/.cache:" "$(human_readable "$(home_cache_size)")"
    printf '  %-28s %s\n' "~/.local:" "$(human_readable "$(home_local_size)")"

    header "MODULE APPLICABILITY"
    for mod in apt kernels logs temporary snap flatpak desktop docker python nodejs development ide ai-models git duplicates large-files orphaned-data snapshots open-files; do
        if module_available "$mod"; then
            info "  [available] ${mod}"
        else
            info "  [unavailable] ${mod}"
        fi
    done
}
