#!/usr/bin/env bash
#
# ubuntu-deep-clean.sh — Intelligent Disk Space Reclamation Utility
#
# Production-grade, modular, configuration-driven disk space management for
# Ubuntu. Philosophy: aggressive discovery, conservative deletion, maximum
# transparency.
#
# Default execution is read-only (audit mode). No destructive action occurs
# without an explicit plan + apply workflow and confirmation.
#
# Modes:
#   --audit                Read-only discovery (default)
#   --dry-run --profile X  Show proposed actions without executing
#   --clean --profile X    Execute approved cleanup (safe|deep|aggressive)
#   --interactive          Approve individual actions interactively
#   --plan --output FILE   Generate a machine-readable plan
#   --apply FILE           Apply a previously generated plan
#   --largest-files | --duplicates | ...   report-only analysis modes
#
# Safety: never runs entirely as root; least privilege via per-command sudo;
# hard-coded protected paths; L1-L4 risk classification; no eval; no symlink
# following; plan treated as untrusted data with checksum validation.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$SCRIPT_DIR"

# Shell engineering: restrictive umask, safe temp dir handled by common.sh
umask 077

# ---------------------------------------------------------------------------
# Source libraries
# ---------------------------------------------------------------------------
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/safety.sh
source "$SCRIPT_DIR/lib/safety.sh"
# shellcheck source=lib/discovery.sh
source "$SCRIPT_DIR/lib/discovery.sh"
# shellcheck source=lib/planner.sh
source "$SCRIPT_DIR/lib/planner.sh"
# shellcheck source=lib/executor.sh
source "$SCRIPT_DIR/lib/executor.sh"
# shellcheck source=lib/reporting.sh
source "$SCRIPT_DIR/lib/reporting.sh"

# ---------------------------------------------------------------------------
# Module registry -> source files
# ---------------------------------------------------------------------------
declare -A MODULE_FILES=(
    [apt]="$SCRIPT_DIR/modules/apt.sh"
    [kernels]="$SCRIPT_DIR/modules/kernels.sh"
    [logs]="$SCRIPT_DIR/modules/logs.sh"
    [temporary]="$SCRIPT_DIR/modules/temporary.sh"
    [snap]="$SCRIPT_DIR/modules/snap.sh"
    [flatpak]="$SCRIPT_DIR/modules/flatpak.sh"
    [desktop]="$SCRIPT_DIR/modules/desktop.sh"
    [docker]="$SCRIPT_DIR/modules/docker.sh"
    [python]="$SCRIPT_DIR/modules/python.sh"
    [nodejs]="$SCRIPT_DIR/modules/nodejs.sh"
    [development]="$SCRIPT_DIR/modules/development.sh"
    [ide]="$SCRIPT_DIR/modules/ide.sh"
    [ai-models]="$SCRIPT_DIR/modules/ai-models.sh"
    [git]="$SCRIPT_DIR/modules/git.sh"
    [duplicates]="$SCRIPT_DIR/modules/duplicates.sh"
    [large-files]="$SCRIPT_DIR/modules/large-files.sh"
    [orphaned-data]="$SCRIPT_DIR/modules/orphaned-data.sh"
    [snapshots]="$SCRIPT_DIR/modules/snapshots.sh"
    [open-files]="$SCRIPT_DIR/modules/open-files.sh"
)

# Modules eligible for execution (have a real execute path beyond report-only)
EXECUTABLE_MODULES=(apt kernels logs temporary snap flatpak desktop docker python nodejs development ide)

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------
load_config() {
    local config_file="${CONFIG_FILE:-$PROJECT_ROOT/config/cleanup.conf}"
    if [[ -f "$config_file" ]]; then
        info "Loaded configuration: ${config_file}"
        validate_config || fatal "Invalid configuration in ${config_file}"
    else
        warn "No configuration file at ${config_file}; using built-in defaults."
    fi
}

validate_config() {
    local errors=0

    # Profile must be one of safe/deep/aggressive
    local profile
    profile="$(config_get "default_profile" "general" 2>/dev/null || echo "safe")"
    case "$profile" in
        safe|deep|aggressive) ;;
        *) error "Invalid default_profile '${profile}' (expected safe|deep|aggressive)"; errors=$((errors+1)) ;;
    esac

    # temp_max_age_days must be a positive integer
    local tage
    tage="$(config_get "temp_max_age_days" "retention" 2>/dev/null || echo 2)"
    if [[ ! "$tage" =~ ^[0-9]+$ ]] || (( tage < 1 )); then
        error "Invalid temp_max_age_days '${tage}' (must be a positive integer)"; errors=$((errors+1))
    fi

    # quarantine_retention_days positive integer
    local qret
    qret="$(config_get "quarantine_retention_days" "quarantine" 2>/dev/null || echo 30)"
    if [[ ! "$qret" =~ ^[0-9]+$ ]] || (( qret < 1 )); then
        error "Invalid quarantine_retention_days '${qret}' (must be a positive integer)"; errors=$((errors+1))
    fi

    # duplicate_min_size_bytes positive integer
    local dmin
    dmin="$(config_get "duplicate_min_size_bytes" "thresholds" 2>/dev/null || echo 1048576)"
    if [[ ! "$dmin" =~ ^[0-9]+$ ]] || (( dmin < 1 )); then
        error "Invalid duplicate_min_size_bytes '${dmin}'"; errors=$((errors+1))
    fi

    # max_parallel_jobs positive integer
    local mpj
    mpj="$(config_get "max_parallel_jobs" "general" 2>/dev/null || echo 2)"
    if [[ ! "$mpj" =~ ^[0-9]+$ ]] || (( mpj < 1 )); then
        error "Invalid max_parallel_jobs '${mpj}'"; errors=$((errors+1))
    fi

    return $errors
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
parse_args() {
    MODE="audit"
    PROFILE="safe"
    DRY_RUN=false
    ASSUME_YES=false
    INTERACTIVE=false
    OUTPUT_FORMAT="text"
    APPLY_PLAN_FILE=""
    CONFIG_FILE=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --audit)
                MODE="audit"; shift ;;
            --dry-run)
                MODE="dry-run"; DRY_RUN=true; shift ;;
            --clean)
                MODE="clean"; shift ;;
            --profile)
                [[ $# -ge 2 ]] || fatal "--profile requires an argument (safe|deep|aggressive)"
                PROFILE="$2"; shift 2 ;;
            --interactive)
                MODE="interactive"; INTERACTIVE=true; shift ;;
            --plan)
                MODE="plan"; shift ;;
            --apply)
                MODE="apply"; shift ;;
            --output)
                [[ $# -ge 2 ]] || fatal "--output requires a file path"
                APPLY_PLAN_FILE="$2"; shift 2 ;;
            --config)
                [[ $# -ge 2 ]] || fatal "--config requires a path"
                CONFIG_FILE="$2"; shift 2 ;;
            --yes|-y)
                ASSUME_YES=true; shift ;;
            --only)
                [[ $# -ge 2 ]] || fatal "--only requires a comma-separated module list"
                ONLY_MODULES="$2"; shift 2 ;;
            --exclude)
                [[ $# -ge 2 ]] || fatal "--exclude requires a comma-separated module list"
                EXCLUDE_MODULES="$2"; shift 2 ;;
            --largest-files|--largest-directories|--duplicates|--old-files|--orphaned-data|--deleted-open-files|--inode-analysis|--mount-analysis|--development-analysis|--ai-model-analysis)
                MODE="analysis"
                ANALYSIS_MODE="${1#--}"; shift ;;
            -h|--help)
                show_help; exit 0 ;;
            *)
                error "Unknown option: $1"; show_help; exit 1 ;;
        esac
    done
}

show_help() {
    cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS]

Modes:
  --audit                  Read-only discovery (default)
  --dry-run --profile X    Show proposed actions without executing
  --clean --profile X      Execute approved cleanup (safe|deep|aggressive)
  --interactive            Approve individual actions interactively
  --plan --output FILE     Generate a machine-readable plan (JSON)
  --apply FILE             Apply a previously generated plan
  --largest-files | --duplicates | --deleted-open-files | --inode-analysis |
    --mount-analysis | --development-analysis | --ai-model-analysis
                         Report-only analysis modes

Options:
  --profile safe|deep|aggressive   Cleanup profile (default: safe)
  --output FILE              Write plan/report to FILE (with --plan)
  --apply FILE               Apply plan from FILE
  --config FILE              Configuration file path
  --yes                      Assume yes (non-interactive; fail-closed for L3)
  --only MODULES             Comma-separated modules to include
  --exclude MODULES          Comma-separated modules to exclude
  -h, --help                 Show this help

Safety: default execution is read-only. Destructive actions require explicit
approval. Protected paths are never deleted.
EOF
}

# ---------------------------------------------------------------------------
# Module selection filtering
# ---------------------------------------------------------------------------
module_enabled() {
    local mod="$1"
    # --only whitelist
    if [[ -n "${ONLY_MODULES:-}" ]]; then
        local m
        for m in $(echo "$ONLY_MODULES" | tr ',' ' '); do
            [[ "$m" == "$mod" ]] && return 0
        done
        return 1
    fi
    # --exclude blacklist
    if [[ -n "${EXCLUDE_MODULES:-}" ]]; then
        local m
        for m in $(echo "$EXCLUDE_MODULES" | tr ',' ' '); do
            [[ "$m" == "$mod" ]] && return 1
        done
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Load and run a module's discovery
# ---------------------------------------------------------------------------
run_module_discovery() {
    local mod="$1"
    local file="${MODULE_FILES[$mod]}"
    [[ -f "$file" ]] || { warn "Module file missing: ${file}"; return 0; }
    # shellcheck source=./modules/$mod.sh
    source "$file"
    local fn var
    var="MODULE_${mod^^}_DISCOVER"; var="${var//-/_}"
    fn="${!var}"
    if [[ -n "$fn" ]] && declare -f "$fn" >/dev/null 2>&1; then
        "$fn"
    else
        warn "Module ${mod} has no discover function."
    fi
}

# ---------------------------------------------------------------------------
# Discover all enabled modules
# ---------------------------------------------------------------------------
run_discovery() {
    step "Running discovery across modules..."
    local mod
    for mod in "${!MODULE_FILES[@]}"; do
        module_enabled "$mod" || continue
        if module_available "$mod"; then
            run_module_discovery "$mod"
        else
            info "Module '${mod}' not available in this environment; skipping discovery."
        fi
    done
    success "Discovery complete: ${#DISCOVERED_ACTIONS[@]} actions found."
}

# ---------------------------------------------------------------------------
# Run an analysis mode (report-only)
# ---------------------------------------------------------------------------
run_analysis_mode() {
    case "$ANALYSIS_MODE" in
        largest-files|largest-directories)
            run_module_discovery "large-files" 2>/dev/null || true
            ;;
        duplicates)
            run_module_discovery "duplicates" 2>/dev/null || true
            ;;
        deleted-open-files)
            run_module_discovery "open-files" 2>/dev/null || true
            ;;
        inode-analysis)
            info "Inode analysis: $(df -i / | awk 'NR==2{print $5}' ) inode use on /"
            ;;
        mount-analysis)
            discover_filesystems
            ;;
        development-analysis)
            run_module_discovery "development" 2>/dev/null || true
            ;;
        ai-model-analysis)
            run_module_discovery "ai-models" 2>/dev/null || true
            ;;
        orphaned-data)
            run_module_discovery "orphaned-data" 2>/dev/null || true
            ;;
        old-files)
            info "Old-files analysis uses temp module thresholds; see --dry-run."
            ;;
        *)
            fatal "Unknown analysis mode: ${ANALYSIS_MODE}"
            ;;
    esac
}

# ---------------------------------------------------------------------------
# Build plan from discovered actions
# ---------------------------------------------------------------------------
build_plan() {
    run_discovery
    generate_plan "$APPLY_PLAN_FILE"
}

# ---------------------------------------------------------------------------
# Apply a plan file
# ---------------------------------------------------------------------------
apply_plan() {
    local plan_file="$APPLY_PLAN_FILE"
    validate_plan_file "$plan_file" || exit 1
    validate_plan "$plan_file" || { error "Plan validation failed."; exit 1; }
    # Load actions into DISCOVERED_ACTIONS
    local loaded
    loaded="$(load_plan_actions "$plan_file")" || { error "Failed to load plan actions."; exit 1; }
    DISCOVERED_ACTIONS=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && DISCOVERED_ACTIONS+=("$line")
    done <<< "$loaded"

    # Re-validate preconditions before executing (safety re-check)
    step "Re-validating plan preconditions before execution..."
    local record keep=0 dropped=0
    for record in "${DISCOVERED_ACTIONS[@]}"; do
        local IFS='|'
        local -a fields=($record)
        local target="${fields[3]}" mod="${fields[1]}" op="${fields[2]}"
        if ! revalidate_target "$target" "${mod}/${op}"; then
            warn "Precondition failed for ${op} on ${target}; skipping."
            dropped=$((dropped+1))
            continue
        fi
        DISCOVERED_ACTIONS[keep]="$record"
        keep=$((keep+1))
    done
    # compact array
    local -a compact=()
    local i
    for ((i=0;i<keep;i++)); do compact+=("${DISCOVERED_ACTIONS[$i]}"); done
    DISCOVERED_ACTIONS=("${compact[@]}")

    info "Plan actions after revalidation: ${#DISCOVERED_ACTIONS[@]}"

    init_quarantine
    execute_pending
}

# ---------------------------------------------------------------------------
# Run cleanup execution (discover -> confirm -> execute)
# ---------------------------------------------------------------------------
run_clean() {
    run_discovery
    init_quarantine

    local record
    for record in "${DISCOVERED_ACTIONS[@]}"; do
        local IFS='|'
        local -a fields=($record)
        local id="${fields[0]}" mod="${fields[1]}" op="${fields[2]}"
        local target="${fields[3]}" bytes="${fields[4]}" risk="${fields[5]}"

        # Report-only L4: always skip execution
        if [[ "$risk" == "L4" ]]; then
            SKIPPED_ACTIONS+=("$record")
            continue
        fi

        # Interactive: confirm each
        if [[ "$INTERACTIVE" == "true" ]]; then
            if [[ "$risk" == "L3" ]]; then
                confirm_typed "$id" "${fields[7]}" || { SKIPPED_ACTIONS+=("$record"); continue; }
            else
                confirm "${fields[7]}" || { SKIPPED_ACTIONS+=("$record"); continue; }
            fi
        fi

        # Non-interactive clean: L1/L2 category confirmation handled in execute_action
        execute_action "$record"
    done
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    make_temp_dir
    acquire_lock

    # Set report/log paths
    mkdir -p "$REPORT_DIR"
    LOG_FILE="${TEMP_DIR}/ubuntu-deep-clean.log"

    require_non_root_for_user_ops

    case "$MODE" in
        audit)
            header "ubuntu-deep-clean.sh — AUDIT (read-only)"
            run_full_assessment
            run_discovery
            print_terminal_summary
            write_text_report "$REPORT_FILE"
            write_markdown_report
            write_csv_report
            write_json_report
            ;;
        dry-run)
            header "ubuntu-deep-clean.sh — DRY RUN (profile: ${PROFILE})"
            run_discovery
            info "Proposed actions (no changes will be made):"
            local record
            for record in "${DISCOVERED_ACTIONS[@]}"; do
                local IFS='|'
                local -a fields=($record)
                echo "  [${fields[0]}] ${fields[1]}/${fields[2]} -> ${fields[3]}  est=$(human_readable ${fields[4]})  risk=${fields[5]}  approval=${fields[6]}"
            done
            print_terminal_summary
            ;;
        clean)
            header "ubuntu-deep-clean.sh — CLEAN (profile: ${PROFILE})"
            run_clean
            print_terminal_summary
            write_text_report "$REPORT_FILE"
            ;;
        interactive)
            header "ubuntu-deep-clean.sh — INTERACTIVE"
            INTERACTIVE=true
            run_clean
            print_terminal_summary
            ;;
        plan)
            header "ubuntu-deep-clean.sh — PLAN GENERATION"
            [[ -n "$APPLY_PLAN_FILE" ]] || fatal "--output is required with --plan"
            build_plan
            ;;
        apply)
            header "ubuntu-deep-clean.sh — APPLY PLAN"
            [[ -n "$APPLY_PLAN_FILE" ]] || fatal "A plan file is required with --apply"
            apply_plan
            print_terminal_summary
            ;;
        analysis)
            header "ubuntu-deep-clean.sh — ANALYSIS: ${ANALYSIS_MODE} (report-only)"
            run_analysis_mode
            ;;
    esac

    release_lock
    cleanup_temp
    success "Done."
}

main "$@"
