# Changelog

## 4.0.0 (2026-12-28)

- Run independent stages under one scheduler. Each stage has its own interval rotation, capacity check and priority for fixed windows and triggers. All existing entries default to Stage A without rewriting the schedule.
- Create stages with stable letter IDs and optional names. Rename a stage or move any service with the wizard or command line. Inspect stages, assignments and links with `--check` and the JSON commands.
- Link selected services across stages with `--sync-with`. Coordinate dependency warm-up and start requests while letting each service finish independently. Keep shared helpers running until the last user releases them.
- Fix the missing space after the primary service prompt, offer stage and link choices, and show a preview before saving wizard changes.
- Require Bash 5.1 or later for the multi-stage scheduler. Ubuntu Noble and Resolute both meet this requirement.

## 3.2.0 (2026-12-15)

- Add recurring `--trigger` times for jobs that exit on their own. Choose option 3 in the wizard or use `octoserat add --unit report.service --trigger 03:00` for a daily job.
- Support daily, weekly and monthly triggers with dependency warm-up and shutdown delays. Release the slot after local completion and cleanup. Existing fixed windows retain their full duration.
- Record each scheduled start attempt before calling systemd. Skip triggers that are at least 60 seconds late and avoid repeat attempts after a restart.
- Switch between triggers and windows with `update`. Include triggers in JSON output, the manual and Bash completion.

## 3.1.0 (2026-12-15)

- Manage individual schedule entries with `add`, `update`, `remove`, `enable` and `disable`. Preview changes with `--dry-run`.
- Inspect entries with `list` and `show`, both supporting `--json`.
- Serialize schedule edits, validate the complete result and preserve private backups. Retain paused entries in the wizard and idle when no services are enabled.
- Show local time and the UTC offset in `--check`. Extend the manual and Bash completion for direct commands.

## 3.0.1 (2026-12-10)

- Remove the standalone migration command and compatibility wrapper.
- Preserve user schedules and active services during APT upgrades. Scheduling rules are unchanged.

## 3.0.0 – first APT package (2026-12-10)

- Release 3.0.0 as the first APT package, following the 2.2.0 standalone runtime.
- Deliver the Bash scheduler and systemd user unit through the signed OctoLeo APT repository for Ubuntu Noble and Resolute.
- Add an installed `octoserat configure` wizard and explicit migration from the standalone installation while preserving per-user schedules.
- Use APT for installation, upgrade and removal. Keep package-owned files shared and user configuration private.
- Ship a manual page, Bash completion and a runnable example for projects. Test the Debian package lifecycle alongside the existing scheduler behavior.

## 2.2.0 - 2026-07-11

- Replaced the top-level `install.sh` entry point with `octoserat.sh`.
- Moved the scheduler runtime source to `src/octoserat`.
- Moved the user unit to `systemd/octoserat.service` and the example config to `config/octoserat.conf.example`.
- Added SHA-256 verification before staging, after staging, and after atomic runtime installation.
- Added `%h/.local/share/doc/octoserat/SHA256SUMS.installed` as an installed-file manifest.
- Made every successful manager run verify and refresh the installed runtime even when configuration is unchanged.
- Added automatic restart of an already-active OctoSerat user service when runtime, unit, or configuration content changes.
- Kept inactive OctoSerat services inactive during installation and update.
- Added `--uninstall` and `--uninstall --yes` for complete user-space removal.
- Added tests for stale-runtime replacement, hash verification, active-service restart, unchanged-runtime behavior, uninstall, and the new repository layout.

## 2.1.1 - 2026-07-11

- Changed the existing-config installer flow to ask separately whether current services should be edited and whether more services should be added.
- Added field-by-field editing of existing interval and fixed-time services with every current value offered as the default.
- Kept declaration order while editing and retained unchanged values by pressing Enter.
- Allowed existing service types, units, schedules, dependencies, and timing values to be changed without rebuilding the whole configuration.
- Added `-` as an explicit way to remove an existing dependency list during editing.
- Changed `--reconfigure` to edit the current configuration instead of replacing it.
- Preserved the installed config exactly when both editing and adding are declined.
- Expanded installer tests for interval defaults, fixed-time defaults, edit-then-add, and non-destructive reconfiguration.

## 2.1.0 - 2026-07-11

- Added fixed-time service windows with daily, weekly, and monthly recurrence.
- Added fixed windows that cross midnight.
- Added monthly date handling that skips months without the configured day.
- Added fixed-time priority and interval preemption at dependency-dispatch time.
- Added fixed-time dependency warm-up and shutdown lifecycle support.
- Added support for fixed-time-only configurations.
- Updated the installer to distinguish interval and fixed-time services.
- Updated rerun behavior so existing configs can be extended safely.
- Added timestamped config backups before appending or reconfiguring.
- Expanded the Bash test suite for calendar, preemption, update, and installer behavior.

## 2.0.0 - 2026-07-11

- Rebuilt OctoSerat as a Bash-only scheduler.
- Removed the Python runtime and TOML parser requirement.
- Added a shell-native declarative configuration format.
- Retained strict `systemctl --user` and user-local `%h` paths.
- Added deterministic first-service startup and single-service operation.
- Added optional ordered dependencies with warm-up and shutdown delays.
- Added deadline-based selection using integer arithmetic.
- Added an interactive first-install configuration wizard.
- Added Bash-only unit and integration tests.
- Added GitHub Actions validation for pull requests targeting `master`.
