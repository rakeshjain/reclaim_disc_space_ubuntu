#!/bin/bash
# ======================================================================
# Ubuntu Disk Space Manager - Comprehensive System Cleanup (Improved)
# Author: Rakesh Jain's Assistant 😊
# ======================================================================

set -euo pipefail

# -----------------------------
# Command-Line Arguments Parsing
# -----------------------------
ASSUME_YES=false
DRY_RUN=false

show_help() {
  cat << EOF
Usage: $(basename "$0") [OPTIONS]

Options:
  -y, --yes          Assume yes to all prompts (non-interactive mode)
  -d, --dry-run      Show what would be cleaned without deleting files
  -h, --help         Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)
      ASSUME_YES=true
      shift
      ;;
    -d|--dry-run)
      DRY_RUN=true
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      show_help
      exit 1
      ;;
  esac
done

# -----------------------------
# Root Check
# -----------------------------
if [[ $EUID -ne 0 ]]; then
  echo -e "\e[31m[ERROR] This script must be run with sudo or as root.\e[0m" >&2
  exit 1
fi

# -----------------------------
# Color and helper functions
# -----------------------------
if [ -t 1 ]; then
  BOLD="\e[1m"; RED="\e[31m"; GREEN="\e[32m"; YELLOW="\e[33m"; BLUE="\e[34m"; RESET="\e[0m"
else
  BOLD=""; RED=""; GREEN=""; YELLOW=""; BLUE=""; RESET=""
fi

info()    { echo -e "${BLUE}[INFO]${RESET} $*"; }
step()    { echo -e "${YELLOW}👉 ${BOLD}$*${RESET}"; }
success() { echo -e "${GREEN}[DONE]${RESET} $*"; }
warn()    { echo -e "${RED}[WARN]${RESET} $*"; }
header()  { echo -e "\n${BOLD}${BLUE}=== $* ===${RESET}\n"; }

# Command runner wrapper for dry runs (system/root)
run_cmd() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YELLOW}[DRY RUN] Would run:${RESET} $*"
  else
    "$@"
  fi
}

# Command runner wrapper for user-space commands
run_user_cmd() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YELLOW}[DRY RUN] Would run as $REAL_USER:${RESET} $*"
  else
    sudo -u "$REAL_USER" "$@"
  fi
}

# Prompt confirmation helper
confirm() {
  local prompt="$1"
  if [[ "$ASSUME_YES" == "true" ]]; then
    return 0
  fi
  read -p "$prompt [y/N] " -n 1 -r || true
  echo
  if [[ $REPLY =~ ^[Yy]$ ]]; then
    return 0
  fi
  return 1
}

# Human-readable space formatter
human_readable() {
  local kb=$1
  if (( kb < 0 )); then
    echo "0 KB"
    return
  fi
  awk -v kb="$kb" 'BEGIN {
    if (kb < 1024) {
      printf "%d KB\n", kb
    } else if (kb < 1048576) {
      printf "%.2f MB\n", kb / 1024
    } else {
      printf "%.2f GB\n", kb / 1048576
    }
  }'
}

# -----------------------------
# Determine Real User and Home
# -----------------------------
if [[ -n "${SUDO_USER:-}" ]]; then
  REAL_USER="$SUDO_USER"
  REAL_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
else
  REAL_USER=$(whoami)
  REAL_HOME="$HOME"
fi

# Capture initial space
BEFORE_FREE=$(df / | awk 'NR==2 {print $4}')

# -----------------------------
# Initial System Information
# -----------------------------
# Temporarily disable pipefail to prevent SIGPIPE errors from head command terminating the script
set +o pipefail

header "SYSTEM DISK USAGE BEFORE CLEANUP"
step "Overall disk usage:"
df -hT

echo -e "\n${YELLOW}Top 10 largest directories in /var:${RESET}"
sudo du -h --max-depth=2 /var 2>/dev/null | sort -hr | head -n 10

echo -e "\n${YELLOW}Top 10 largest directories in /home:${RESET}"
sudo du -h --max-depth=2 /home 2>/dev/null | sort -hr | head -n 10

echo -e "\n${YELLOW}Top 10 largest files in / (larger than 100MB):${RESET}"
sudo find / -type f -size +100M -exec ls -lah {} \; 2>/dev/null | sort -k 5 -hr | head -n 10

echo "------------------------------------------------------------"

# Re-enable pipefail for strict error handling
set -o pipefail

# -----------------------------
# System Package Cleanup
# -----------------------------
header "SYSTEM PACKAGE CLEANUP"

step "Updating package lists..."
if ! run_cmd sudo apt-get update; then
  warn "Failed to update package lists. Check internet connection. Proceeding with cleanup anyway."
fi

step "Safely managing kernel versions..."
CURRENT_KERNEL=$(uname -r | sed -r 's/-[a-z]+//')
KERNEL_PKGS=$(dpkg --list | grep '^ii\s*linux-image-[0-9]' | awk '{print $2}' | sort -V || true)

if [[ -z "$KERNEL_PKGS" ]]; then
  info "No kernel packages found to manage."
else
  CURRENT_INDEX=0
  INDEX=1
  for pkg in $KERNEL_PKGS; do
    if [[ $pkg == *"$CURRENT_KERNEL"* ]]; then
      CURRENT_INDEX=$INDEX
      break
    fi
    ((INDEX++))
  done

  if [[ "$CURRENT_INDEX" -eq 0 ]]; then
    warn "Active kernel ($CURRENT_KERNEL) not found in installed packages list. Skipping old kernel removal for safety."
  else
    KEEP_INDICES="$CURRENT_INDEX"
    if (( CURRENT_INDEX > 1 )); then
      PREV_INDEX=$((CURRENT_INDEX - 1))
      KEEP_INDICES="$PREV_INDEX $KEEP_INDICES"
    fi

    KEEP_KERNELS=""
    REMOVE_KERNELS=""
    INDEX=1
    for pkg in $KERNEL_PKGS; do
      if [[ " $KEEP_INDICES " == *" $INDEX "* ]]; then
        KEEP_KERNELS="$KEEP_KERNELS $pkg"
      else
        REMOVE_KERNELS="$REMOVE_KERNELS $pkg"
      fi
      ((INDEX++))
    done

    KEEP_KERNELS=$(echo $KEEP_KERNELS | xargs)
    REMOVE_KERNELS=$(echo $REMOVE_KERNELS | xargs)

    if [[ -n "$REMOVE_KERNELS" ]]; then
      echo -e "\n${YELLOW}The following old kernels can be safely removed:${RESET}"
      echo "$REMOVE_KERNELS" | tr ' ' '\n' | sed 's/^/  - /'
      echo -e "\n${GREEN}The following kernels will be kept:${RESET}"
      echo "$KEEP_KERNELS" | tr ' ' '\n' | sed 's/^/  - /'
      
      if confirm "Do you want to remove the old kernels listed above?"; then
        for kernel in $REMOVE_KERNELS; do
          run_cmd sudo apt-get remove --purge -y "$kernel"
        done
        run_cmd sudo update-grub
        success "Old kernels removed successfully."
      else
        info "Skipping kernel removal."
      fi
    else
      info "No old kernels found to remove."
    fi
  fi
fi

# -----------------------------
# System Logs Cleanup
# -----------------------------
header "SYSTEM LOGS CLEANUP"

step "Cleaning systemd journal logs..."
run_cmd sudo journalctl --vacuum-time=7d
run_cmd sudo journalctl --vacuum-size=100M

step "Removing rotated and compressed log files..."
run_cmd sudo find /var/log -type f \( -name "*.gz" -o -name "*.log.*" -o -name "*.1" \) -delete

step "Rotating active log files..."
run_cmd sudo logrotate -f /etc/logrotate.conf 2>/dev/null || true

step "Removing system crash reports and coredumps..."
run_cmd sudo rm -rf /var/crash/* 2>/dev/null || true
run_cmd sudo rm -rf /var/lib/systemd/coredump/* 2>/dev/null || true

# -----------------------------
# System Journal Configuration
# -----------------------------
header "SYSTEM JOURNAL CONFIGURATION"

step "Checking current systemd journal log size limit..."
CURRENT_LIMIT=$(grep -E '^SystemMaxUse=' /etc/systemd/journald.conf 2>/dev/null | cut -d= -f2 || echo "")
info "Current SystemMaxUse: ${CURRENT_LIMIT:-Default (10% of filesystem)}"

NEW_LIMIT=""
if [[ "$ASSUME_YES" == "true" ]]; then
  if [[ -z "$CURRENT_LIMIT" ]]; then
    NEW_LIMIT="100M"
    info "Non-interactive mode: Setting journal limit to default ${NEW_LIMIT}."
  fi
else
  read -p "👉 Enter new journal log size limit (e.g., 200M, 500M, 1G) or press Enter to skip: " NEW_LIMIT || true
fi

if [[ -n "$NEW_LIMIT" ]]; then
  run_cmd sudo cp /etc/systemd/journald.conf /etc/systemd/journald.conf.bak
  
  if grep -q '^SystemMaxUse=' /etc/systemd/journald.conf 2>/dev/null; then
    run_cmd sudo sed -i "s/^SystemMaxUse=.*/SystemMaxUse=${NEW_LIMIT}/" /etc/systemd/journald.conf
  else
    echo "SystemMaxUse=${NEW_LIMIT}" | run_cmd sudo tee -a /etc/systemd/journald.conf > /dev/null
  fi
  
  for setting in "SystemMaxFileSize=100M" "MaxRetentionSec=1month" "MaxFileSec=7day"; do
    key=$(echo "$setting" | cut -d= -f1)
    if ! grep -q "^${key}=" /etc/systemd/journald.conf 2>/dev/null; then
      echo "$setting" | run_cmd sudo tee -a /etc/systemd/journald.conf > /dev/null
    fi
  done
  
  run_cmd sudo systemctl restart systemd-journald || true
  success "Journal configuration updated. Size limit set to ${NEW_LIMIT}."
fi

# -----------------------------
# User Cache and Temporary Files Cleanup
# -----------------------------
header "USER CACHE AND TEMPORARY FILES CLEANUP"
info "Cleaning caches for user: $REAL_USER (Home: $REAL_HOME)"

step "Cleaning user cache and temporary folders..."
run_user_cmd rm -rf "$REAL_HOME"/.cache/thumbnails/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.thumbnails/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.cache/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.local/share/Trash/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.local/share/recently-used.xbel 2>/dev/null || true

step "Optimizing Tracker (File Indexing) caches..."
if command -v tracker3 &> /dev/null; then
  run_user_cmd tracker3 reset -s -p 2>/dev/null || true
fi
if command -v tracker &> /dev/null; then
  run_user_cmd tracker reset --hard 2>/dev/null || true
fi
run_user_cmd rm -rf "$REAL_HOME"/.cache/tracker* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.local/share/tracker* 2>/dev/null || true

step "Cleaning web browser caches (Google Chrome, Firefox, Brave, Chromium)..."
run_user_cmd rm -rf "$REAL_HOME"/.cache/google-chrome/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.cache/mozilla/firefox/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.cache/BraveSoftware/Brave-Browser/* 2>/dev/null || true
run_user_cmd rm -rf "$REAL_HOME"/.cache/chromium/* 2>/dev/null || true

step "Cleaning temporary files safely..."
# Delete files older than 2 days in /tmp and /var/tmp to protect running sockets/processes
run_cmd find /tmp -mindepth 1 -type f -atime +2 -delete 2>/dev/null || true
run_cmd find /var/tmp -mindepth 1 -type f -atime +2 -delete 2>/dev/null || true

step "Cleaning package manager caches (Flatpak, Snap, Pip, Npm)..."
if command -v flatpak &> /dev/null; then
  run_user_cmd flatpak uninstall --unused -y 2>/dev/null || true
  run_cmd sudo flatpak uninstall --unused -y 2>/dev/null || true
fi

if command -v snap &> /dev/null; then
  step "Configuring Snap to keep only 2 revisions (minimum)..."
  run_cmd sudo snap set system refresh.retain=2 2>/dev/null || true
  
  run_cmd sudo snap refresh --list 2>/dev/null || true
  run_cmd sudo rm -f /var/lib/snapd/cache/* 2>/dev/null || true
  
  # Remove disabled snaps
  DISABLED_SNAPS=$(snap list --all 2>/dev/null | awk '/disabled/{print $1 " " $3}' || true)
  if [[ -n "$DISABLED_SNAPS" ]]; then
    echo "$DISABLED_SNAPS" | while read -r snapname revision; do
      info "Removing old revision $revision of snap $snapname..."
      run_cmd sudo snap remove "$snapname" --revision="$revision" || true
    done
  fi
fi

if command -v pip &> /dev/null; then
  run_user_cmd pip cache purge 2>/dev/null || true
fi

if command -v npm &> /dev/null; then
  run_user_cmd npm cache clean --force 2>/dev/null || true
fi

# -----------------------------
# Optional Docker Cleanup
# -----------------------------
if command -v docker &> /dev/null; then
  if sudo systemctl is-active --quiet docker 2>/dev/null; then
    header "DOCKER CLEANUP"
    if confirm "Do you want to run Docker system prune (removes unused containers, networks, images, and build cache)?"; then
      run_cmd sudo docker system prune -a -f --volumes
    fi
  fi
fi

# -----------------------------
# Final Package Database Cleanup
# -----------------------------
header "FINAL SYSTEM CLEANUP"

step "Cleaning APT and autoremoving unused packages..."
run_cmd sudo apt-get autoremove -y --purge

# Get list of residual configs and purge them safely
rc_pkgs=$(dpkg -l | grep '^rc' | awk '{print $2}' || true)
if [[ -n "$rc_pkgs" ]]; then
  echo -e "\n${YELLOW}The following residual configuration packages will be purged:${RESET}"
  echo "$rc_pkgs" | sed 's/^/  - /'
  if confirm "Do you want to purge these packages?"; then
    for pkg in $rc_pkgs; do
      run_cmd sudo dpkg --purge "$pkg"
    done
  fi
else
  info "No residual configuration packages found."
fi

run_cmd sudo apt-get clean
run_cmd sudo apt-get autoclean

step "Clearing Software Center (PackageKit) cache..."
run_cmd sudo rm -rf /var/cache/PackageKit/* 2>/dev/null || true

if confirm "Do you want to clear APT package lists cache (freeing ~300-500MB, but requires running 'apt update' next time)?"; then
  step "Clearing APT package lists cache..."
  run_cmd sudo rm -rf /var/lib/apt/lists/*
fi

step "Updating system locate database..."
run_cmd sudo updatedb 2>/dev/null || true

# -----------------------------
# Swap Files Optimization
# -----------------------------
header "SWAP FILES OPTIMIZATION"

step "Inspecting swap files and partitions..."
if command -v swapon &> /dev/null; then
  swapon --show || true
  echo
  
  # Check for swap files in common paths or fstab (deduplicated)
  SWAP_FILES=$(grep -E 'swap' /etc/fstab | awk '{print $1}' | grep -E '^\/' | grep -v 'uuid' || true)
  for f in $(echo "/swapfile /swap.img $SWAP_FILES" | tr ' ' '\n' | sort -u); do
    if [[ -f "$f" ]]; then
      info "Found swap file: $f ($(du -sh "$f" 2>/dev/null | cut -f1 || echo 'unknown size'))"
    fi
  done
  
  echo -e "\n${YELLOW}Swap Space Optimization Advice:${RESET}"
  echo -e "- If your system has high RAM (e.g., >= 8GB) and you are critically short on disk space,"
  echo -e "  you can reduce the swap size (e.g. from 4GB to 1GB or 2GB) or disable it if unused."
  echo -e "- To safely resize an active swap file (e.g., /swap.img):"
  echo -e "  1. Disable it: sudo swapoff /swap.img"
  echo -e "  2. Resize it (e.g., to 2G): sudo dd if=/dev/zero of=/swap.img bs=1M count=2048 oflag=append conv=notrunc"
  echo -e "  3. Reformat it: sudo mkswap /swap.img"
  echo -e "  4. Enable it: sudo swapon /swap.img"
  echo -e "- Unused swap files that are not active in the 'swapon' list above can be safely deleted."
  
  # Check for inactive swap files and offer deletion
  ACTIVE_SWAPS=$(swapon --show --noheadings | awk '{print $1}' || true)
  for f in /swapfile /swap.img; do
    if [[ -f "$f" ]] && ! echo "$ACTIVE_SWAPS" | grep -xFq "$f"; then
      warn "Found inactive swap file: $f. It is not currently used by the system."
      if confirm "Do you want to delete this inactive swap file $f?"; then
        run_cmd sudo rm -f "$f"
        success "Inactive swap file $f removed."
      fi
    fi
  done
fi

# -----------------------------
# Final Disk Usage Summary
# -----------------------------
header "DISK USAGE SUMMARY"

AFTER_FREE=$(df / | awk 'NR==2 {print $4}')
RECLAIMED=$(( AFTER_FREE > BEFORE_FREE ? AFTER_FREE - BEFORE_FREE : 0 ))

echo -e "${GREEN}=== FINAL DISK USAGE ===${RESET}"
df -hT /

echo -e "\n${BOLD}${GREEN}Reclaimed Space: $(human_readable "$RECLAIMED")${RESET}"

success "\n✅ Disk cleanup and optimization completed successfully! 🎉"
echo -e "\n${BOLD}You may need to restart your system for all changes to take effect.${RESET}"
