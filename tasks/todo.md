# Code-Review Findings Fixes

## Important (security/correctness) — Round 1

- [x] Fix mawk-incompatible `\s` awk patterns -> `[[:space:]]` (kernels.sh:27, apt.sh:34, apt.sh:107)
- [x] Fix package-name targets rejected by validate_path_safe (kernels.sh add_action target, apt.sh target)
- [x] Add missing operations to ALLOWED_OPERATIONS (ide_cache_clear, remove_dev_cache, docker_prune, docker_volume_remove)
- [x] Fix exit-code masking in kernels_execute / apt_execute (check apt-get status, not update-grub)
- [x] Fix require_non_root_for_user_ops to refuse to continue as root (exit non-zero)

## Nit (lower severity) — Round 1

- [x] Wire quarantine_file into execute_action before single-file destructive removal
- [x] Scope logs.sh remove_crash_report to *.crash files instead of whole /var/crash tree

## Important (security/correctness) — Round 2

- [x] Fix IFS='|' leak in execute_action/execute_pending into validate_path_safe (configured protected paths not enforced)
- [x] Fix unquoted `for p in $configured` in get_prefix_protected_paths (paths with spaces mis-split)
- [x] Remove duplicate `is_under_protected` in common.sh (shadowed by safety.sh copy)
- [x] Remove `-all` from metapackage skip in apt.sh (legit kernel flavor `-all`)
- [x] Exact uname -r match in apt_remove_old_kernel (no suffix stripping / glob over-match)
- [x] Wire L2 confirmation into execute_action so L2 category actions aren't executed unconfirmed

## Already verified correct (no change needed)

- `local rc=$?` in apt.sh/kernels.sh correctly captures apt-get exit status (tested; review finding #6/#7 was mistaken)

All committed on `fix/code-review-findings`, PR #3.
