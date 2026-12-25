# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

`ubuntu-deep-clean.sh` — Intelligent Disk Space Reclamation Utility for Ubuntu. It's a modular, configuration-driven bash script that performs read-only discovery first, then proposes destructive cleanup actions for explicit user approval (audit → dry-run → clean → plan/apply workflow). Philosophy: aggressive discovery, conservative deletion, maximum transparency. Never runs entirely as root; privileged operations use per-command sudo.

## Repository structure

```
ubuntu-deep-clean.sh    # Main orchestrator: arg parsing, mode dispatch, module registry, main()
lib/
  common.sh             # Logging, confirmation, config parsing, path helpers, run_cmd wrappers, action records
  safety.sh             # Safety policy: ALLOWED_OPERATIONS, validate_path_safe, revalidate_target, require_non_root_for_user_ops
  discovery.sh          # Module availability checks
  planner.sh            --plan/--apply JSON plan generation, checksum, expiry, validation
  executor.sh           # execute_action, execute_pending, exec_cmd (least-privilege router), quarantine helpers
  reporting.sh          # Text/Markdown/CSV/JSON report writers
modules/                # One file per cleanup area (apt, kernels, logs, temporary, snap, flatpak, desktop, docker, python, nodejs, development, ide, ai-models, git, duplicates, large-files, orphaned-data, snapshots, open-files)
  Each module exposes <mod>_discover() and <mod>_execute() and registers MODULE_<MOD>_DISCOVER / MODULE_<MOD>_EXECUTE.
config/cleanup.conf     # Ini-style config (protection, retention, thresholds, quarantine, confirmation). Data, not executable shell.
tests/                  # TAP-formatted tests: functional_tests.bash, safety_tests.bash, security_audit_tests.bash (run with `prove`)
reports/                # Generated run reports (gitignored-ish; do not commit)
```

## Key architecture concepts

- **Action record**: a pipe-separated string stored in `DISCOVERED_ACTIONS`:
  `id|module|operation|target|bytes_est|risk|approval|description|consequences|reversible|regenerable|filesystem`
  Built by `add_action()` in `lib/common.sh:439`.
- **Discovery → plan → apply**: `run_discovery()` sources each enabled module and calls its `_discover` function, which `add_action`s candidates. `--plan` serializes to JSON with a SHA-256 checksum and 24h expiry (`lib/planner.sh`). `--apply` re-validates preconditions, then calls `execute_pending()` → `execute_action()` per record.
- **Execution safety** (`lib/executor.sh:execute_action`): tilde-expands target → `validate_path_safe` (rejects empty/relative/traversal/protected paths) → L4 skip → `is_allowed_operation` allowlist → risk-aware confirmation → `revalidate_target` (symlink/mount/pseudo-fs/protected re-check immediately before execution) → module `_execute` function → captures rc, counts reclaimed bytes, records success/skip/error.
- **Least privilege** (`exec_cmd` in `lib/executor.sh:91`): targets under `$HOME`, `/tmp`, `/var/tmp` run as the real user; everything else routes through `sudo` per-command. The script itself must not run as root (`require_non_root_for_user_ops` only warns currently — see known issue below).
- **Protected paths**: `/boot`, `/etc`, `/proc`, `/sys`, `/dev`, `/run`, `/bin`, `/sbin`, `/lib`, `/lib64`, dpkg/apt lock paths, plus config-supplied paths and mount roots. `validate_path_safe` rejects them; `is_exact_protected` blocks `/`, `/boot`, `/boot/efi`.
- **Risk levels** L1–L4: L1 auto-approvable only with `--yes`; L2/L2 require confirmation (fail-closed non-interactively); L3 requires typed confirmation (never auto-approved); L4 is report-only, never executed.
- **awk is mawk on Ubuntu**: do NOT use `\s`, `\w`, or other GNU-awk escapes in `awk` patterns — mawk does not support them. Use `[[:space:]]` / POSIX character classes instead. This is a live bug in `modules/kernels.sh:27` and `modules/apt.sh:34,107` (see known issues).

## Common commands

Run tests (TAP via `prove`):
```
prove tests/functional_tests.bash tests/safety_tests.bash tests/security_audit_tests.bash
```
Run a single test file:
```
prove tests/safety_tests.bash
```
Syntax-check all shell scripts:
```
for f in ubuntu-deep-clean.sh lib/*.sh modules/*.sh tests/*.bash; do bash -n "$f" || echo "FAIL: $f"; done
```
Run the script (read-only audit, safe default):
```
./ubuntu-deep-clean.sh --audit
```
Dry run (show proposed actions, no changes):
```
./ubuntu-deep-clean.sh --dry-run --profile safe
```
Execute cleanup:
```
./ubuntu-deep-clean.sh --clean --profile safe
```
Generate / apply a plan:
```
./ubuntu-deep-clean.sh --plan --output /tmp/plan.json
./ubuntu-deep-clean.sh --apply /tmp/plan.json
```

## Python

If any Python is needed, use `uv` (never system pip, never `sudo pip`). `python3` is aliased to `uv run python3` in this environment.

## Known issues (do not reintroduce; fix when touching related code)

1. `modules/kernels.sh:27` and `modules/apt.sh:34,107` use `awk '/^ii\s+.../'` — `\s` is unsupported by mawk (Ubuntu's default awk), so kernel discovery matches zero packages. Replace `\s` with `[[:space:]]`.
2. `lib/executor.sh:execute_action` runs `validate_path_safe` on every target, but kernels/apt pass bare package names or `"system (apt)"` as the target, which are rejected as relative paths — kernel and old-kernel removal is non-functional. Pass a real filesystem path or exempt non-path targets.
3. `lib/safety.sh:ALLOWED_OPERATIONS` omits `ide_cache_clear`, `remove_dev_cache`, `docker_prune` — those modules' actions are silently skipped at execution. Add them to the allowlist.
4. `lib/executor.sh:201` captures `rc=$?` after the module function returns; `kernels_execute`/`apt_execute` run `apt-get ...` then `update-grub`, so `rc` reflects `update-grub`, masking `apt-get` failures. Check each command's status inside the module function.
5. `lib/safety.sh:require_non_root_for_user_ops` only warns when EUID==0 and returns 0, contradicting the least-privilege policy. It should refuse to continue (exit non-zero) when invoked as root.
6. Quarantine (`init_quarantine`/`quarantine_file` in `lib/executor.sh`) exists but is never wired into `execute_action` before destructive removal.
7. `modules/logs.sh:remove_crash_report` runs `find /var/crash -mindepth 1 -delete`, over-broad — scope to `*.crash` files.

## Pull request / commit conventions

- Conventional commits: `feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`. Subject ≤ 72 chars, imperative mood.
- Always create a branch from `main` (`feat/<name>`, `fix/<name>`, `chore/<name>`); never commit directly to `main`.
- Every branch merges to `main` via a PR with a description explaining what and why.
- End commit messages with:
  `Co-Authored-By: Claude Code <noreply@anthropic.com>`
- End PR descriptions with:
  `🤖 Generated with [Claude Code](https://claude.com/claude-code)`
- Keep GitHub repos private unless the user says otherwise. Never commit secrets, `.env`, or credentials.
