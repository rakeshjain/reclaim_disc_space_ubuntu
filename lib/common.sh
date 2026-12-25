#!/usr/bin/env bash
#
# lib/common.sh — Shared helpers for ubuntu-deep-clean.sh
#
# Provides: logging, colors, confirmation, human-readable formatting,
# argument parsing helpers, temporary directory management, file locking,
# signal handling, and safe command execution wrappers.
#
# This file is sourced by ubuntu-deep-clean.sh. It performs no action on
# its own and is safe to source multiple times.

# ---------------------------------------------------------------------------
# Strict mode
# ---------------------------------------------------------------------------
set -uo pipefail

# ---------------------------------------------------------------------------
# Global state (set by the main script before sourcing, or here with defaults)
# ---------------------------------------------------------------------------
SCRIPT_NAME="ubuntu-deep-clean.sh"
# SCRIPT_DIR and PROJECT_ROOT are set by the main script before sourcing.
# Do not clobber them; fall back to lib-relative only when sourcing standalone.
: "${SCRIPT_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
: "${PROJECT_ROOT:=${SCRIPT_DIR}}"

DRY_RUN=false
ASSUME_YES=false
INTERACTIVE=false
QUIET=false
VERBOSE=false
MODE="audit"                 # audit | dry-run | clean | interactive | plan | apply | analysis
PROFILE="safe"               # safe | deep | aggressive
CONFIG_FILE=""
APPLY_PLAN_FILE=""
OUTPUT_FORMAT="text"         # text | markdown | json | csv | html
REPORT_DIR="${PROJECT_ROOT}/reports"
LOG_FILE=""

# Runtime context
REAL_USER="${SUDO_USER:-$(whoami)}"
REAL_HOME="${HOME}"
if [[ -n "${SUDO_USER:-}" ]]; then
    REAL_HOME="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || echo "$HOME")"
fi

# Temp & lock
TEMP_DIR=""
LOCK_FILE="${TEMP_DIR:-/tmp}/ubuntu-deep-clean.lock"
LOCK_FD=9

# Results accumulators (populated by modules / reporting)
declare -a DISCOVERED_ACTIONS=()
declare -a EXECUTED_ACTIONS=()
declare -a SKIPPED_ACTIONS=()
declare -a ERRORS=()
declare -a WARNINGS=()

TOTAL_ESTIMATED_BYTES=0
TOTAL_RECLAIMED_BYTES=0

# ---------------------------------------------------------------------------
# Colors (disabled when output is not a terminal)
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    BOLD="\e[1m"; RED="\e[31m"; GREEN="\e[32m"; YELLOW="\e[33m"
    BLUE="\e[34m"; MAGENTA="\e[35m"; CYAN="\e[36m"; RESET="\e[0m"
else
    BOLD=""; RED=""; GREEN=""; YELLOW=""; BLUE=""; MAGENTA=""; CYAN=""; RESET=""
fi

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log() {
    local level="$1"; shift
    local message="$*"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    local line="${timestamp} [${level}] ${message}"
    echo -e "$line" >&2
    if [[ -n "$LOG_FILE" ]]; then
        echo -e "$line" >> "$LOG_FILE" 2>/dev/null || true
    fi
}

info()  { log "INFO"  "$*"; }
step()  { log "STEP"  "$*"; }
success(){ log "OK"   "$*"; }
warn()  { log "WARN"  "$*"; }
error() { log "ERROR" "$*"; ERRORS+=("$(date '+%Y-%m-%d %H:%M:%S') $*"); }
fatal() { log "FATAL" "$*"; exit 1; }

header() {
    echo -e "\n${BOLD}${BLUE}=== $* ===${RESET}\n" >&2
}

# ---------------------------------------------------------------------------
# Human-readable byte formatting
# ---------------------------------------------------------------------------
human_readable() {
    local bytes="$1"
    if [[ ! "$bytes" =~ ^[0-9]+$ ]]; then
        echo "0 B"
        return
    fi
    if (( bytes < 1024 )); then
        echo "${bytes} B"
    elif (( bytes < 1048576 )); then
        awk -v b="$bytes" 'BEGIN{printf "%.2f KB", b/1024}'
    elif (( bytes < 1073741824 )); then
        awk -v b="$bytes" 'BEGIN{printf "%.2f MB", b/1048576}'
    else
        awk -v b="$bytes" 'BEGIN{printf "%.2f GB", b/1073741824}'
    fi
}

bytes_to_kb() {
    local bytes="$1"
    if [[ ! "$bytes" =~ ^[0-9]+$ ]]; then echo 0; return; fi
    echo $(( bytes / 1024 ))
}

# Convert a possibly-multi-line/non-numeric value to a clean integer.
to_int() {
    local digits
    digits="$(printf '%s' "$1" | tr -dc '0-9')"
    digits="${digits:-0}"
    echo "$digits"
}

# ---------------------------------------------------------------------------
# Confirmation prompts (never default to Yes)
# ---------------------------------------------------------------------------
# `--yes` may only pre-approve Level 1 (approved safe) cleanup. Levels 2 and 3
# require interactive confirmation; in non-interactive mode they fail closed
# (skip). `confirm_typed` (Level 3) is NEVER auto-approved by `--yes`.
# ---------------------------------------------------------------------------
confirm() {
    local prompt="$1"
    local risk="${2:-L1}"
    if [[ "$ASSUME_YES" == "true" && "$risk" == "L1" ]]; then
        warn "Non-interactive: auto-approving L1 '${prompt}' (--yes was given)"
        return 0
    fi
    if [[ "$INTERACTIVE" == "false" && "$MODE" != "interactive" ]]; then
        # Non-interactive clean: L1/L2 category approval is handled by the
        # caller (execute_action). For anything requiring interactive input,
        # fail closed.
        error "Confirmation required for '${prompt}' but non-interactive mode is active. Aborting (fail closed)."
        return 1
    fi
    read -p "${BOLD}${YELLOW}[CONFIRM]${RESET} ${prompt} [y/N] " -n 1 -r || true
    echo >&2
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        return 0
    fi
    return 1
}

# Typed confirmation for high-risk actions (user must type the action id).
# NEVER auto-approved by --yes.
confirm_typed() {
    local action_id="$1"
    local description="$2"
    if [[ "$ASSUME_YES" == "true" ]]; then
        error "Non-interactive: typed confirmation for '${action_id}' cannot be auto-approved by --yes. Fail closed."
        return 1
    fi
    local typed
    read -p "${BOLD}${RED}[HIGH-RISK]${RESET} Type '${action_id}' to confirm: ${description} [type exactly: ${action_id}] " typed || true
    echo >&2
    if [[ "$typed" == "$action_id" ]]; then
        return 0
    fi
    warn "Typed confirmation did not match '${action_id}'. Action skipped."
    return 1
}

# ---------------------------------------------------------------------------
# Safe command execution (dry-run aware, least privilege)
# ---------------------------------------------------------------------------
run_cmd() {
    if [[ "$DRY_RUN" == "true" ]]; then
        info "[DRY RUN] Would run: $*"
        return 0
    fi
    "$@"
}

run_cmd_sudo() {
    if [[ "$DRY_RUN" == "true" ]]; then
        info "[DRY RUN] Would run (sudo): $*"
        return 0
    fi
    sudo "$@"
}

run_cmd_as_user() {
    local user="$1"; shift
    if [[ "$DRY_RUN" == "true" ]]; then
        info "[DRY RUN] Would run as ${user}: $*"
        return 0
    fi
    sudo -u "$user" "$@"
}

# ---------------------------------------------------------------------------
# Temporary directory (restrictive umask, cleaned on exit)
# ---------------------------------------------------------------------------
make_temp_dir() {
    TEMP_DIR="$(mktemp -d -t ubuntu-deep-clean.XXXXXX)" || fatal "Cannot create temp directory"
    chmod 700 "$TEMP_DIR"
    LOCK_FILE="${TEMP_DIR}/ubuntu-deep-clean.lock"
    info "Temporary directory: ${TEMP_DIR}"
}

cleanup_temp() {
    if [[ -n "${TEMP_DIR:-}" && -d "$TEMP_DIR" ]]; then
        rm -rf "$TEMP_DIR" 2>/dev/null || true
    fi
}

# ---------------------------------------------------------------------------
# File locking (prevent concurrent executions)
# ---------------------------------------------------------------------------
acquire_lock() {
    mkdir -p "$(dirname "$LOCK_FILE")" 2>/dev/null || true
    exec {LOCK_FD}>"$LOCK_FILE" || fatal "Cannot open lock file ${LOCK_FILE}"
    if ! flock -n "$LOCK_FD" 2>/dev/null; then
        fatal "Another instance of ${SCRIPT_NAME} is already running (lock held)."
    fi
    info "Acquired lock on ${LOCK_FILE}"
}

release_lock() {
    if [[ -n "${LOCK_FD:-}" ]]; then
        flock -u "$LOCK_FD" 2>/dev/null || true
        exec {LOCK_FD}>&- 2>/dev/null || true
    fi
}

# ---------------------------------------------------------------------------
# Signal handling / cleanup
# ---------------------------------------------------------------------------
handle_interrupt() {
    warn "Received interrupt. Cleaning up and exiting."
    release_lock
    cleanup_temp
    exit 130
}

trap handle_interrupt INT TERM
trap 'release_lock; cleanup_temp' EXIT

# ---------------------------------------------------------------------------
# Config parsing helpers (key=value, ini-like, NOT executable shell)
# ---------------------------------------------------------------------------
# Read a config value. Returns value on stdout, exit 1 if missing.
config_get() {
    local key="$1"
    local section="${2:-}"
    local file="${CONFIG_FILE:-${PROJECT_ROOT}/config/cleanup.conf}"
    [[ -f "$file" ]] || return 1
    # Simple ini support: [section] then key=value. Comments start with # or ;
    local in_section=0
    local found=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        # strip leading whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        # skip comments and blanks
        [[ -z "$line" || "$line" == \#* || "$line" == \;* ]] && continue
        # section header
        if [[ "$line" =~ ^\[(.+)\]$ ]]; then
            if [[ -n "$section" && "${BASH_REMATCH[1]}" == "$section" ]]; then
                in_section=1
            else
                in_section=0
            fi
            continue
        fi
        if [[ -z "$section" || "$in_section" == "1" ]]; then
            if [[ "$line" =~ ^([^=]+)=(.*)$ ]]; then
                local k="${BASH_REMATCH[1]}"
                local v="${BASH_REMATCH[2]}"
                # trim whitespace
                k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
                v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
                # strip surrounding quotes
                v="${v#\"}"; v="${v%\"}"
                if [[ "$k" == "$key" ]]; then
                    found="$v"
                    if [[ -z "$section" ]]; then
                        echo "$found"
                        return 0
                    fi
                fi
            fi
        fi
    done < "$file"
    if [[ -n "$found" ]]; then
        echo "$found"
        return 0
    fi
    return 1
}

config_get_bool() {
    local key="$1" section="${2:-}" default="${3:-false}"
    local val
    val="$(config_get "$key" "$section" 2>/dev/null)" || { echo "$default"; return 0; }
    case "$val" in
        true|yes|1|on) echo "true" ;;
        false|no|0|off) echo "false" ;;
        *) echo "$default" ;;
    esac
}

config_get_list() {
    local key="$1" section="${2:-}"
    local val
    val="$(config_get "$key" "$section" 2>/dev/null)" || return 1
    # comma-separated list; trim spaces around items
    local IFS=','
    local item
    for item in $val; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [[ -n "$item" ]] && echo "$item"
    done
}

# ---------------------------------------------------------------------------
# Path safety helpers
# ---------------------------------------------------------------------------
# Resolve a path without following symlinks for the final component checks.
is_absolute() {
    [[ "$1" == /* ]]
}

get_protected_paths() {
    # Built-in hard-coded protected paths (never overridable to weaken safety)
    local builtins=(
        /boot /boot/efi /etc /proc /sys /dev /run /bin /sbin /lib /lib64
        /var/lib/dpkg /var/lib/apt /var/cache/apt/archives.lock
        /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend
    )
    local p
    for p in "${builtins[@]}"; do echo "$p"; done
    # Config-supplied additional protected paths (strengthen only)
    local configured
    configured="$(config_get_list "protected_paths" "protection" 2>/dev/null)" || true
    for p in $configured; do echo "$p"; done
    # Protect root and every mounted filesystem root
    local mnt
    while IFS= read -r mnt; do
        [[ -n "$mnt" ]] && echo "$mnt"
    done < <(list_mount_points 2>/dev/null) || true
}

# ---------------------------------------------------------------------------
# Mount-point listing (read-only)
# ---------------------------------------------------------------------------
list_mount_points() {
    findmnt -n -o TARGET 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Require a command; report if missing (never fatal here — modules decide)
# ---------------------------------------------------------------------------
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

require_command() {
    local cmd="$1"
    if ! command_exists "$cmd"; then
        warn "Required command not found: ${cmd}"
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Disk usage for a path (read-only), returns bytes
# ---------------------------------------------------------------------------
path_size_bytes() {
    local target="$1"
    [[ -e "$target" || -L "$target" ]] || { echo 0; return; }
    # Use du --apparent-size for apparent, du for allocated. Default allocated.
    local kb
    kb="$(du -sk "$target" 2>/dev/null | awk '{print $1}')"
    kb="${kb:-0}"
    echo $(( kb * 1024 ))
}

dir_size() {
    local target="$1"
    [[ -d "$target" ]] || { echo 0; return; }
    du -sb "$target" 2>/dev/null | awk '{print $1}' || echo 0
}

# ---------------------------------------------------------------------------
# Check if a path is on a given filesystem
# ---------------------------------------------------------------------------
path_filesystem() {
    local target="$1"
    df --output=source "$target" 2>/dev/null | tail -n1 | tr -d ' '
}

# ---------------------------------------------------------------------------
# Action record management
#
# An action is a pipe-separated record stored in DISCOVERED_ACTIONS:
#   id|module|operation|target|bytes_est|risk|approval|description|consequences|reversible|regenerable|filesystem
# ---------------------------------------------------------------------------
ACTION_ID_COUNTER="${ACTION_ID_COUNTER:-0}"

next_action_id() {
    ACTION_ID_COUNTER=$((ACTION_ID_COUNTER + 1))
    printf 'A%d' "$ACTION_ID_COUNTER"
}

add_action() {
    local module="$1" operation="$2" target="$3" bytes_est="$4"
    local risk="${5:-L4}" approval="${6:-manual}"
    local description="${7:-}" consequences="${8:-}"
    local reversible="${9:-no}" regenerable="${10:-unknown}"
    local filesystem="${11:-unknown}"
    local id
    # Increment counter in this shell (no subshell) to keep IDs unique.
    ACTION_ID_COUNTER=$((ACTION_ID_COUNTER + 1))
    id="A${ACTION_ID_COUNTER}"
    # Sanitize numeric estimate: keep digits only
    bytes_est="$(printf '%s' "$bytes_est" | tr -dc '0-9')"
    bytes_est="${bytes_est:-0}"
    # Sanitize fields: remove newlines/pipes to keep record parseable
    description="${description//$'\n'/ }"
    description="${description//|/\\|}"
    consequences="${consequences//$'\n'/ }"
    consequences="${consequences//|/\\|}"
    target="${target//$'\n'/ }"
    local record="${id}|${module}|${operation}|${target}|${bytes_est}|${risk}|${approval}|${description}|${consequences}|${reversible}|${regenerable}|${filesystem}"
    DISCOVERED_ACTIONS+=("$record")
    TOTAL_ESTIMATED_BYTES=$((TOTAL_ESTIMATED_BYTES + bytes_est))
    LAST_ACTION_ID="$id"
}

# List actions matching a module (and optionally risk)
list_actions_by_module() {
    local module="$1" risk="${2:-}"
    local record
    for record in "${DISCOVERED_ACTIONS[@]}"; do
        local m="${record%%|*}"
        local rest="${record#*|}"
        m="$rest"; m="${m%%|*}"
        # Actually parse properly
        local IFS='|'
        local -a fields=($record)
        if [[ "${fields[1]}" == "$module" ]]; then
            if [[ -z "$risk" || "${fields[5]}" == "$risk" ]]; then
                echo "$record"
            fi
        fi
    done
}

# ---------------------------------------------------------------------------
# Validate a cleanup plan JSON file exists and is readable
# ---------------------------------------------------------------------------
validate_plan_file() {
    local file="$1"
    [[ -f "$file" ]] || { error "Plan file not found: ${file}"; return 1; }
    [[ -r "$file" ]] || { error "Plan file not readable: ${file}"; return 1; }
    return 0
}
