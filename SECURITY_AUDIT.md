# Ubuntu Deep Clean — Adversarial Security Audit Report

**Reviewer:** Principal Linux Security Engineer / Adversarial QA Auditor
**Scope:** `ubuntu-deep-clean.sh`, `lib/`, `modules/`, `config/`, `tests/`
**Method:** Static review of every destructive operation traced from CLI → config → plan → validation → execution; isolated test fixtures used for bypass attempts (never the real machine).

## Rating key
- **Critical:** can delete system/personal data or gain privilege without authorization.
- **High:** can bypass a fundamental safety check or cause system/application failure.
- **Medium:** weakens defense-in-depth, misleading estimates, or unimplemented safety feature.
- **Low:** minor correctness or documentation issue.

## Findings

| ID | Severity | File:Line | Root cause | Status |
|----|----------|-----------|------------|--------|
| SEC-01 | High | lib/common.sh:136-158 | `--yes` auto-approved L3 typed and L2 category confirmations | FIXED |
| SEC-02 | High | lib/executor.sh | Privileged ops (apt-get, journalctl) ran as invoking user or whole-script-as-root; no per-command sudo | FIXED |
| SEC-03 | High | lib/executor.sh:108 | Tilde `~` targets never expanded; user-space cleanup never executed, estimates inflated | FIXED |
| SEC-04 | Medium | lib/safety.sh / lib/executor.sh | `validate_path_safe` dead code; `revalidate_target` didn't reject relative/`..`/null | FIXED |
| SEC-05 | Medium | lib/executor.sh:38-64 | Quarantine never called in execution path | PARTIAL |
| SEC-06 | Medium | modules/apt.sh:133 | Comment claimed autoremove "simulated" but executes for real | FIXED |
| SEC-07 | Medium | ubuntu-deep-clean.sh | Configuration values not validated | FIXED |
| SEC-08 | Low | lib/common.sh:403 | Apparent size vs allocated space conflated | DOCUMENTED |
| SEC-09 | Low | modules/logs.sh:81 | Crash cleanup deletes whole tree | DOCUMENTED |

---

### SEC-01 — `--yes` bypasses L3 typed confirmation and L2 category confirmation

**Root cause:** `confirm()` (common.sh:136) and `confirm_typed()` (common.sh:156) both return 0 immediately when `ASSUME_YES=true`, before any risk check. `execute_action()` (executor.sh:132) gates L3 on `confirm_typed`, which `--yes` nullifies.

**Failure scenario:** Attacker/operator runs `./ubuntu-deep-clean.sh --clean --profile aggressive --yes`. L3 kernel removal (`apt_remove_old_kernel`) and L2 category actions (autoremove, journal vacuum, crash cleanup) are auto-approved without the user typing the action ID or any interactive confirmation.

**Impact:** High-risk destructive package/kernel removal and log destruction without explicit per-action authorization. Violates spec §10 ("Never default confirmation prompts to Yes", "Non-interactive execution must fail closed", "Require typed confirmation for high-risk actions").

**Recommended fix:** `--yes` may only pre-approve L1 (approved safe cleanup). L2/L3 require interactive confirmation; in non-interactive mode they must fail closed (skip). `confirm_typed` must never be auto-approved by `--yes`.

**Regression test:** Run `--clean --profile deep --yes` in a non-interactive harness; assert L3 action is skipped and an "authorization unavailable" error is logged; assert L1 action still proceeds.

---

### SEC-02 — No least-privilege; privileged operations lack sudo

**Root cause:** Module execute functions (e.g. `apt_execute` apt.sh:127-133, `kernels_execute` kernels.sh:69, `logs_execute` logs.sh:74-78) call `run_cmd` (common.sh:173), which runs as the invoking user. There is no per-command `sudo`. Running as non-root → apt-get/journalctl fail. Running as root → entire cleanup runs as root (violates least privilege, spec §15).

**Failure scenario:** Non-root user runs `--clean`; `apt-get clean/autoremove` fails with permission error, action marked failed but script continues. Or user runs script as `sudo ./ubuntu-deep-clean.sh --clean`; all modules run as root, expanding blast radius of any bug.

**Impact:** Partial failures / confusing errors as non-root; excessive privilege if run as root.

**Recommended fix:** System-path operations (under `/`, outside `$HOME`) must use `run_cmd_sudo`; user-path operations use `run_cmd` as the real user. The script itself must never require root.

**Regression test:** As non-root, assert system actions either succeed via sudo prompt or fail with a clear sudo error, not silent permission denial; assert script does not require EUID=0.

---

### SEC-03 — Tilde `~` not expanded in action targets

**Root cause:** `add_action` stores targets like `~/.cache/fontconfig` literally (common.sh:449). `revalidate_target` (safety.sh:164) tests `[[ -e "$target" ]]` where `~` is not expanded inside `[[ ]]`, so the literal path does not exist → action skipped. Estimated bytes for user caches are counted but never reclaimable.

**Failure scenario:** `--clean --profile deep` reports "Estimated reclaimable: 55 GB" including ~700 MB browser cache, ~42 MB Claude cache, etc., but those actions are skipped at execution because `~/.cache/...` doesn't exist literally. User is misled about recoverable space; dry-run/plan/in execution disagree.

**Impact:** Misleading estimates; user-space cleanup (desktop, python, nodejs, ide, orphaned-data under home) never executes.

**Recommended fix:** Expand `~` (and `~user`) to `$HOME` in `add_action` before storing the target; `revalidate_target` operates on the expanded absolute path.

**Regression test:** Add action with target `~/.cache/fontconfig`; assert stored target starts with `$HOME/` and `revalidate_target` does not skip due to nonexistence.

---

### SEC-04 — `validate_path_safe` is dead code; relative/`..` paths not rejected at execution

**Root cause:** `validate_path_safe` (common.sh:67) is defined but never called. `action_is_safe` (safety.sh:232) calls it but is never invoked. `execute_action` → `revalidate_target` checks protected prefixes and mount roots but NOT absolute-ness, `..`, or null bytes.

**Failure scenario:** If any module is extended to pass a relative or `..`-containing target, `revalidate_target` would not reject it, and `find "$target" ... -delete` could resolve relative to an unexpected CWD or traverse upward.

**Impact:** Defense-in-depth gap; path traversal possible if a module is added with a non-absolute target.

**Recommended fix:** Call `validate_path_safe` (or `action_is_safe`) at the top of `execute_action` before `revalidate_target`.

**Regression test:** Feed `execute_action` a record with target `/etc/../tmp` or `relative/path`; assert it is rejected before any filesystem operation.

---

### SEC-05 — Quarantine never used in execution path

**Root cause:** `init_quarantine()` and `quarantine_file()` exist (executor.sh:23-64) but `execute_action` (executor.sh:108) never calls `quarantine_file` before deletion. Quarantine is "disabled by default" and effectively unimplemented.

**Impact:** Spec §12 quarantine with verify-before-delete not available even when enabled.

**Recommended fix:** Wire `quarantine_file` into single-file destructive operations before removal; for bulk `find -delete` operations, document that quarantine does not apply.

---

### SEC-06 — `apt-get autoremove --purge` not simulated despite comment

**Root cause:** `apt_execute` (apt.sh:133) runs `apt-get autoremove --purge -y` for real. Module header comment (apt.sh:10) claims "(simulated before approval)".

**Impact:** Misleading documentation; operators may believe a dry-run/simulation occurs.

**Recommended fix:** Remove the false "simulated" claim; keep L2 category confirmation as the authorization gate.

---

### SEC-07 — Configuration not validated

**Root cause:** `load_config` (ubuntu-deep-clean.sh) only checks file existence. `PROFILE`, `temp_max_age_days`, etc. are consumed without range/value validation. E.g. `temp_max_age_days=0` → `find -atime +0` deletes files accessed today; bad profile silently used.

**Impact:** Invalid config silently applied, potentially aggressive cleanup.

**Recommended fix:** Validate config values (profile in {safe,deep,aggressive}; age thresholds positive integers; etc.) and fail with a clear error on invalid config.

---

### SEC-08 — Apparent size vs allocated space conflated

**Root cause:** `dir_size` (common.sh:403) uses `du -sb` (apparent size). Estimated reclaimable totals treat apparent size as allocatable space; sparse files overstate recovery.

**Impact:** Estimates may exceed actual filesystem recovery.

**Recommended fix:** Label estimates as "apparent size" or use allocated blocks (`du -sb` reports apparent; use `du -sB1` for allocated) and mark uncertain estimates.

---

### SEC-09 — Crash cleanup deletes whole tree recursively

**Root cause:** `remove_crash_report` (logs.sh:81) `find /var/crash -mindepth 1 -delete` removes every entry including subdirectories.

**Impact:** Acceptable for /var/crash (intended to be cleared), but over-broad; should target crash report files only.

**Recommended fix:** Scope to `*.crash`/apport files, or keep as-is with documentation (low risk since /var/crash is crash-data-only).

---

## Resolution

Critical and high findings (SEC-01, SEC-02, SEC-03) will be fixed below. Medium findings (SEC-04 through SEC-07) will be fixed where feasible; SEC-08/SEC-09 are low and documented.
