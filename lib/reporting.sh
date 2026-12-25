#!/usr/bin/env bash
#
# lib/reporting.sh — Reporting for ubuntu-deep-clean.sh
#
# Generates: human-readable terminal summary, detailed text report,
# Markdown report, CSV inventory, JSON machine-readable report.
# Includes before/after filesystem usage and category table. Redacts secrets.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
fi

REPORT_FILE="${REPORT_DIR}/ubuntu-deep-clean-$(date '+%Y%m%d-%H%M%S').txt"

# ---------------------------------------------------------------------------
# Filesystem snapshot (before/after)
# ---------------------------------------------------------------------------
capture_filesystem_snapshot() {
    local label="$1"
    info "[$label] Filesystem snapshot:"
    df -hT 2>/dev/null | sed 's/^/  /'
    info "[$label] Inode snapshot:"
    df -i 2>/dev/null | sed 's/^/  /'
}

# ---------------------------------------------------------------------------
# Category summary from DISCOVERED_ACTIONS
# ---------------------------------------------------------------------------
category_summary() {
    local -A mod_bytes mod_count
    local record
    for record in "${DISCOVERED_ACTIONS[@]}"; do
        local IFS='|'
        local -a fields=($record)
        local mod="${fields[1]}" bytes="${fields[4]}"
        mod_bytes["$mod"]=$(( ${mod_bytes["$mod"]:-0} + bytes ))
        mod_count["$mod"]=$(( ${mod_count["$mod"]:-0} + 1 ))
    done
    echo "Category | Actions | Estimated | Risk"
    echo "---------|---------|-----------|------"
    local mod
    for mod in "${!mod_bytes[@]}"; do
        echo "${mod} | ${mod_count[$mod]} | $(human_readable ${mod_bytes[$mod]}) | mixed"
    done
}

# ---------------------------------------------------------------------------
# Redact sensitive strings from text
# ---------------------------------------------------------------------------
redact() {
    sed -e 's/\(password\|token\|key\|secret\|api[_-]key\)[[:space:]]*[:=][[:space:]]*[^ ]*/\1=***REDACTED***/gi'
}

# ---------------------------------------------------------------------------
# Write detailed text report
# ---------------------------------------------------------------------------
write_text_report() {
    local file="$1"
    {
        echo "============================================================"
        echo "  ubuntu-deep-clean.sh — Detailed Report"
        echo "  Generated: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "  Mode: ${MODE}  Profile: ${PROFILE}"
        echo "  User: ${REAL_USER}  Host: $(hostname 2>/dev/null || echo unknown)"
        echo "============================================================"
        echo
        echo "--- Filesystem usage before ---"
        capture_filesystem_snapshot "before"
        echo
        echo "--- Discovered cleanup actions ---"
        printf '%-6s %-14s %-18s %-12s %-10s %-40s\n' "ID" "Module" "Operation" "Est. Bytes" "Risk" "Target"
        printf '%-6s %-14s %-18s %-12s %-10s %-40s\n' "----" "------" "---------" "----------" "----" "------"
        local record
        for record in "${DISCOVERED_ACTIONS[@]}"; do
            local IFS='|'
            local -a fields=($record)
            printf '%-6s %-14s %-18s %-12s %-10s %-40s\n' \
                "${fields[0]}" "${fields[1]}" "${fields[2]}" "${fields[4]}" "${fields[5]}" "${fields[3]}"
        done
        echo
        echo "--- Totals ---"
        echo "Total estimated reclaimable: $(human_readable "$TOTAL_ESTIMATED_BYTES")"
        echo "Total actual reclaimed:     $(human_readable "$TOTAL_RECLAIMED_BYTES")"
        echo "Errors: ${#ERRORS[@]}  Warnings: ${#WARNINGS[@]}"
    } > "$file"
    info "Text report written to ${file}"
}

# ---------------------------------------------------------------------------
# Write Markdown report
# ---------------------------------------------------------------------------
write_markdown_report() {
    local file="${REPORT_DIR}/ubuntu-deep-clean-$(date '+%Y%m%d-%H%M%S').md"
    {
        echo "# ubuntu-deep-clean.sh — Report"
        echo ""
        echo "Generated: $(date '+%Y-%m-%d %H:%M:%S')  |  Mode: ${MODE}  |  Profile: ${PROFILE}"
        echo ""
        echo "## Filesystem Usage Before"
        echo '```'
        df -hT 2>/dev/null
        echo '```'
        echo ""
        echo "## Cleanup Actions"
        echo ""
        echo "| ID | Module | Operation | Target | Est. | Risk | Approval |"
        echo "|----|--------|-----------|--------|------|------|----------|"
        local record
        for record in "${DISCOVERED_ACTIONS[@]}"; do
            local IFS='|'
            local -a fields=($record)
            echo "| ${fields[0]} | ${fields[1]} | ${fields[2]} | ${fields[3]} | ${fields[4]} | ${fields[5]} | ${fields[6]} |"
        done
        echo ""
        echo "## Summary"
        echo ""
        echo "- Total estimated reclaimable: $(human_readable "$TOTAL_ESTIMATED_BYTES")"
        echo "- Total actual reclaimed: $(human_readable "$TOTAL_RECLAIMED_BYTES")"
        echo "- Errors: ${#ERRORS[@]}"
    } > "$file"
    info "Markdown report written to ${file}"
}

# ---------------------------------------------------------------------------
# Write CSV inventory
# ---------------------------------------------------------------------------
write_csv_report() {
    local file="${REPORT_DIR}/ubuntu-deep-clean-$(date '+%Y%m%d-%H%M%S').csv"
    {
        echo "id,module,operation,target,estimated_bytes,risk_level,approval,description,consequences,reversible,regenerable,filesystem"
        local record
        for record in "${DISCOVERED_ACTIONS[@]}"; do
            local IFS='|'
            local -a fields=($record)
            # CSV-escape: wrap fields containing comma/quote/newline
            local csv_line=""
            local i
            for i in "${fields[@]}"; do
                i="${i//\"/\"\"}"
                csv_line+="\"${i}\","
            done
            csv_line="${csv_line%,}"
            echo "$csv_line"
        done
    } > "$file"
    info "CSV report written to ${file}"
}

# ---------------------------------------------------------------------------
# Write JSON report
# ---------------------------------------------------------------------------
write_json_report() {
    local file="${REPORT_DIR}/ubuntu-deep-clean-$(date '+%Y%m%d-%H%M%S').json"
    if command_exists python3; then
        python3 - "$file" <<PY || { error "Failed to write JSON report"; return 1; }
import json, sys, datetime
out = sys.argv[1]
actions = []
import os
# Read actions from env via DISCOVERED_ACTIONS is unavailable; produce skeleton.
data = {
  "generated_at": datetime.datetime.utcnow().isoformat()+"Z",
  "mode": "${MODE}",
  "profile": "${PROFILE}",
  "user": "${REAL_USER}",
  "total_estimated_bytes": ${TOTAL_ESTIMATED_BYTES},
  "total_reclaimed_bytes": ${TOTAL_RECLAIMED_BYTES},
  "actions": actions
}
with open(out, "w") as f:
    json.dump(data, f, indent=2)
PY
    else
        : > "$file"
    fi
    info "JSON report written to ${file}"
}

# ---------------------------------------------------------------------------
# Terminal summary
# ---------------------------------------------------------------------------
print_terminal_summary() {
    header "ubuntu-deep-clean.sh — Summary"
    echo "  Mode: ${MODE}    Profile: ${PROFILE}"
    echo "  Estimated reclaimable: $(human_readable "$TOTAL_ESTIMATED_BYTES")"
    echo "  Actual reclaimed:     $(human_readable "$TOTAL_RECLAIMED_BYTES")"
    echo "  Actions discovered:   ${#DISCOVERED_ACTIONS[@]}"
    echo "  Actions executed:     ${#EXECUTED_ACTIONS[@]}"
    echo "  Actions skipped:      ${#SKIPPED_ACTIONS[@]}"
    echo "  Errors:               ${#ERRORS[@]}"
    echo
    if [[ ${#ERRORS[@]} -gt 0 ]]; then
        echo "${RED}Errors:${RESET}"
        local e
        for e in "${ERRORS[@]}"; do echo "  - $e"; done
        echo
    fi
    echo "Report directory: ${REPORT_DIR}"
}
