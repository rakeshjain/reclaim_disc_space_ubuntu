#!/usr/bin/env bash
#
# modules/docker.sh — Docker / container environments module
#
# Report-focused. Never executes an unrestricted `docker system prune -a --volumes`.
# Volume removal is a separate, individually-approved action with explicit
# data-loss warnings. Running containers, named volumes, anonymous volumes with
# data, bind mounts, compose config, local databases, and credentials are preserved.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

docker_discover() {
    step "Containers: discovering container cleanup opportunities..."

    local runtime=""
    if command_exists docker; then runtime="docker"; elif command_exists podman; then runtime="podman"; elif command_exists containerd; then runtime="containerd"; fi

    if [[ -z "$runtime" ]]; then
        info "  No container runtime installed; report-only."
        info "  Note: never performs 'docker system prune -a --volumes'."
        return 0
    fi

    info "  Container runtime: ${runtime}"

    if ! $runtime info >/dev/null 2>&1; then
        info "  ${runtime} daemon not running; limited discovery."
    fi

    # L2: stopped containers
    add_action "docker" "docker_prune" "stopped containers" 0 \
        "L2" "category" \
        "Remove stopped containers via '$runtime container prune'." \
        "Container filesystems are lost; named volumes preserved unless separately approved." \
        "no" "yes" "root"

    # L2: dangling images
    add_action "docker" "docker_prune" "dangling images" 0 \
        "L2" "category" \
        "Remove dangling images via '$runtime image prune'." \
        "Layers not referenced by any image are lost." \
        "yes" "yes" "root"

    # L3: unused build cache
    add_action "docker" "docker_prune" "build cache" 0 \
        "L3" "category" \
        "Prune build cache via '$runtime builder prune'." \
        "Builds will rebuild layers from scratch next time." \
        "yes" "yes" "root"

    # L3: unused networks
    add_action "docker" "docker_prune" "unused networks" 0 \
        "L3" "category" \
        "Remove unused networks via '$runtime network prune'." \
        "Stopped containers using those networks lose connectivity." \
        "no" "yes" "root"

    # L4 report-only: volumes (never auto; separate individual approval + warning)
    add_action "docker" "docker_volume_remove" "unused volumes" 0 \
        "L4" "manual" \
        "Remove unused volumes — IRREVERSIBLE data loss. Requires separate explicit approval per volume." \
        "All data in removed volumes is permanently lost." \
        "no" "no" "root"

    success "Container discovery complete."
}

docker_execute() {
    local op="$1" target="$2"

    case "$op" in
        docker_prune)
            local runtime=""
            command_exists docker && runtime="docker" || runtime="podman"
            case "$target" in
                "stopped containers") run_cmd $runtime container prune -f ;;
                "dangling images") run_cmd $runtime image prune -f ;;
                "build cache") run_cmd $runtime builder prune -f ;;
                "unused networks") run_cmd $runtime network prune -f ;;
                *) error "Unknown docker prune target: ${target}"; return 1 ;;
            esac
            ;;
        docker_volume_remove)
            # Volumes require explicit per-volume approval handled at executor level.
            warn "Volume removal is report-only here; each volume must be approved individually."
            return 0
            ;;
        *)
            error "Unknown docker operation: ${op}"; return 1
            ;;
    esac
}

MODULE_DOCKER_DISCOVER="docker_discover"
MODULE_DOCKER_EXECUTE="docker_execute"
