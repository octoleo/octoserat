# OctoSerat

OctoSerat is a Bash-only scheduler for **systemd user services**. It manages
configured services in one exclusive execution slot so that two configured
primary services are never deliberately active at the same time.

OctoSerat supports two scheduling models:

1. **Interval services** rotate according to run, preferred-off, and
   maximum-off durations.
2. **Fixed-time services** own the slot during daily, weekly, or monthly time
   windows and temporarily pause interval rotation.

The project remains shell-native:

- No Python runtime
- No TOML parser
- No third-party packages
- No root installation
- No system-level service manager
- No cron entries or separate systemd timers

## Core guarantees

Within the configuration owned by OctoSerat:

- Only one configured primary service is started at a time.
- Every service operation uses `systemctl --user`.
- Only units declared as primaries or dependencies may be controlled.
- Managed units are started and stopped, never enabled or disabled.
- One interval service, one fixed-time service, or any mixture is valid.
- Fixed-time windows take priority over interval rotation.
- Dependencies start in declaration order and stop in reverse order.
- The scheduler uses one process lock, preventing duplicate OctoSerat daemons.

The managed services should remain disabled and normally stopped. OctoSerat
must be their only scheduler. A separate process or user command that starts a
managed service can bypass scheduler-level exclusivity.

Systemd still honors relationships declared inside the managed unit files,
including `Requires=`, `Wants=`, `PartOf=`, `BindsTo=`, `ExecStart=`, and
`ExecStop=`. OctoSerat cannot prevent those native unit relationships from
starting or stopping additional services.

## Requirements

- Bash 5 or newer
- systemd user services
- GNU `date`
- `systemctl`
- `flock`
- Standard GNU userland tools, including `sha256sum`

The target units must be visible to the owning user:

```bash
systemctl --user status target.service
```

## User-space paths

The OctoSerat manager writes only below the current user's home directory:

| Purpose | Path |
|---|---|
| Command | `%h/.local/bin/octoserat` |
| Configuration | `%h/.config/octoserat/octoserat.conf` |
| User unit | `%h/.config/systemd/user/octoserat.service` |
| Runtime lock | `%h/.local/state/octoserat/daemon.lock` |
| Documentation | `%h/.local/share/doc/octoserat/` |
| Installed-file hashes | `%h/.local/share/doc/octoserat/SHA256SUMS.installed` |

`%h` is systemd's home-directory specifier for the user that owns the user
service. OctoSerat derives the corresponding runtime paths from `$HOME`.

## Configuration format

OctoSerat uses a trusted shell configuration instead of TOML. The installed
file is mode `0600` because sourced shell configuration is executable code.

The configuration may contain any mixture of `octoserat_service` and
`octoserat_timed_service` declarations.

## Interval services

### Minimal interval service

```bash
octoserat_service \
    --unit "service-one.service" \
    --run 1m \
    --off 10m \
    --max-off 11m
```

This means:

- Run for one minute.
- Prefer at least ten minutes between stopping and starting again.
- Treat eleven minutes as the maximum-off dispatch deadline while interval
  rotation is active.

`--max-off` is optional and defaults to the value of `--off`.

### Interval service with dependencies

```bash
octoserat_service \
    --unit "service-two.service" \
    --run 5m \
    --off 5m \
    --max-off 6m \
    --dependencies "helper-one.service helper-two.service" \
    --dependency-startup 5s \
    --dependency-shutdown 1s
```

The lifecycle is:

1. Start `helper-one.service`.
2. Start `helper-two.service`.
3. Wait five seconds.
4. Start `service-two.service`.
5. Run it for five minutes unless a fixed-time takeover occurs first.
6. Stop `service-two.service`.
7. Wait one second during a normal interval shutdown.
8. Stop `helper-two.service`.
9. Stop `helper-one.service`.

If a fixed-time service must take over, the active interval primary and its
dependencies are stopped immediately at the takeover boundary. The normal
interval dependency-shutdown delay is skipped so the fixed schedule is not
held back.

### Interval options

| Option | Required | Meaning |
|---|---:|---|
| `--unit` | Yes | Primary systemd user service |
| `--run` | Yes | Primary active duration |
| `--off` | Yes | Preferred time between primary stop and next dispatch |
| `--max-off` | No | Maximum-off dispatch deadline; defaults to `--off` |
| `--dependencies` | No | Ordered, space-separated user-service list |
| `--dependency-startup` | No | Warm-up time before starting the primary |
| `--dependency-shutdown` | No | Delay before stopping dependencies |

## Fixed-time services

Fixed-time services take exclusive priority over interval services. They use
local system time and can repeat daily, weekly, or monthly.

### Every day

```bash
octoserat_timed_service \
    --unit "daily-window.service" \
    --schedule daily \
    --start 08:00 \
    --end 09:00
```

### One day every week

```bash
octoserat_timed_service \
    --unit "friday-window.service" \
    --schedule weekly \
    --day Friday \
    --start 18:00 \
    --end 22:00
```

Weekdays may be written as full names, common abbreviations, or ISO weekday
numbers where Monday is `1` and Sunday is `7`.

### One date every month

```bash
octoserat_timed_service \
    --unit "monthly-window.service" \
    --schedule monthly \
    --day 5 \
    --start 01:00 \
    --end 03:00
```

A monthly day may be from `1` through `31`. Months that do not contain the
configured date are skipped. For example, a service configured for day `31`
does not run in April, June, September, or November.

### Window crossing midnight

An end time earlier than the start time means the window continues into the
next day:

```bash
octoserat_timed_service \
    --unit "overnight.service" \
    --schedule daily \
    --start 22:00 \
    --end 02:00
```

This service starts at 22:00 and stops at 02:00 the following day.

### Fixed-time service with dependencies

```bash
octoserat_timed_service \
    --unit "scheduled-job.service" \
    --schedule weekly \
    --day Friday \
    --start 20:00 \
    --end 23:00 \
    --dependencies "network-helper.service data-helper.service" \
    --dependency-startup 10s \
    --dependency-shutdown 2s
```

For this declaration:

1. Interval rotation yields at 19:59:50.
2. Dependencies start in declaration order.
3. The primary starts at 20:00.
4. The primary stops at 23:00.
5. OctoSerat waits two seconds.
6. Dependencies stop in reverse order.
7. Interval rotation resumes.

If OctoSerat starts or restarts after the dependency-dispatch time, it starts
the dependencies immediately. If the configured primary start time has already
passed, dependencies receive their full warm-up when enough time remains in
the window, after which the primary starts for the remainder of the window.

### Fixed-time options

| Option | Required | Meaning |
|---|---:|---|
| `--unit` | Yes | Primary systemd user service |
| `--schedule` | Yes | `daily`, `weekly`, or `monthly` |
| `--day` | Weekly/monthly | Weekday or day of month |
| `--start` | Yes | Local 24-hour primary start time |
| `--end` | Yes | Local 24-hour primary end time |
| `--dependencies` | No | Ordered, space-separated user-service list |
| `--dependency-startup` | No | How long before primary start dependencies begin |
| `--dependency-shutdown` | No | Delay after primary stop before dependencies stop |

Time values use `HH:MM` or `HH:MM:SS`. Start and end may not be equal.

## Priority and overlap behavior

Fixed-time windows always take priority over intervals.

When a fixed-time dependency-dispatch boundary is reached:

1. The current interval primary is stopped.
2. Its dependencies are stopped immediately in reverse order.
3. The fixed service dependency lifecycle begins.
4. No interval service starts until the fixed lifecycle has completed.

A long fixed-time window may cause interval services to exceed their configured
`--max-off` value. This is intentional because the fixed window explicitly
suspends interval rotation. The scheduler logs overdue interval deadlines when
normal rotation resumes.

Fixed-time windows should normally not overlap. If two windows overlap,
OctoSerat preserves exclusivity and selects the first fixed service declared in
the config. When it ends, another fixed service whose window is still open may
run for the remaining portion of its window. This deterministic behavior avoids
a collision, but overlapping fixed schedules should be corrected in the config
when both services are expected to receive their full windows.

## Interval selection

For every interval service, OctoSerat calculates:

```text
eligible dispatch = last stop + preferred off - dependency startup
dispatch deadline = last stop + maximum off - dependency startup
```

OctoSerat then:

1. Considers interval services whose eligible dispatch time has passed.
2. Selects the earliest dispatch deadline.
3. Resolves equal deadlines by top-to-bottom interval config order.
4. Sleeps until the earliest interval eligibility or fixed-time takeover,
   whichever occurs first.

All duration calculations use Bash integer arithmetic.

### Startup behavior

Whenever OctoSerat starts, it:

1. Loads and validates the configuration.
2. Stops only configured primary and dependency units to establish a clean
   starting state.
3. Checks whether a fixed-time window currently owns the slot.
4. Runs that fixed service immediately when a window is active.
5. Otherwise starts the first interval declaration immediately.
6. Uses normal deadline selection after the first interval lifecycle.

With only fixed-time declarations and no currently active window, OctoSerat
sleeps until the next fixed-time dependency-dispatch boundary.

With only one interval service, the lifecycle remains:

```text
start immediately
run for --run
stop
wait for --off
start again
```

## Duration syntax

Durations accept a whole number and an optional suffix:

```text
30     30 seconds
30s    30 seconds
5m     5 minutes
2h     2 hours
1d     1 day
```

Combined values such as `1m30s` are intentionally not supported. Use `90s`.

## Interval capacity validation

OctoSerat estimates interval-slot utilization using:

```text
slot   = dependency startup + run + dependency shutdown
period = run + maximum off
```

A clearly overloaded interval configuration above 100% is rejected. Fixed-time
windows are not included in this percentage because they deliberately suspend
interval guarantees.

## Repository layout

The repository separates the user-facing manager from the scheduler runtime:

```text
octoserat.sh                     install/update/configure/uninstall manager
src/octoserat                    scheduler runtime source
systemd/octoserat.service        systemd user unit
config/octoserat.conf.example    example configuration
tests/                           Bash unit and integration tests
```

`octoserat.sh` is the only top-level management command. The scheduler source
is not run directly during normal installation; the manager installs it as:

```text
%h/.local/bin/octoserat
```

## Install and update manager

Run the manager as the user that owns the target user services:

```bash
./octoserat.sh
```

Do **not** use `sudo`. The manager rejects root and sudo execution so it cannot
create a scheduler under `/root` or target the wrong systemd user manager.

Every successful manager run performs the following runtime update procedure:

1. Validates the Bash syntax of `src/octoserat` and `octoserat.sh`.
2. Calculates the SHA-256 hash of the repository runtime.
3. Compares it with `%h/.local/bin/octoserat`.
4. Copies changed content to a temporary file in the destination directory.
5. Verifies the temporary file's SHA-256 hash.
6. Atomically moves the verified file into the runtime position.
7. Verifies the installed file's SHA-256 hash again.
8. Writes `%h/.local/share/doc/octoserat/SHA256SUMS.installed`.
9. Reloads the systemd user manager.

This update happens even when the existing service configuration is preserved
without changes. If `octoserat.service` was already active and the runtime,
unit, or configuration changed, the manager restarts that existing user service
after the update. If it was inactive, the manager does not start or enable it.

### First installation

On first installation, the wizard asks:

1. Whether the service is interval-based or fixed-time.
2. The primary user-service name.
3. The appropriate interval or calendar schedule.
4. Optional dependencies and their timing.
5. Whether another service should be added.

The complete generated configuration is validated before any runtime files are
installed. A first installation does not enable or start OctoSerat.

### Updating or extending an existing configuration

Run the same manager again:

```bash
./octoserat.sh
```

When an installed configuration exists, the manager follows this sequence:

1. It asks whether the existing services should be changed.
2. If yes, it walks through every declaration in its current top-to-bottom
   order. Every current value is displayed as the default; press Enter to keep
   it unchanged. The service type, unit, interval or calendar schedule,
   dependencies, and dependency delays may all be changed.
3. It asks whether more services should be added, even when editing was
   declined.
4. It validates the complete resulting configuration.
5. If configuration content changed, it creates a timestamped backup before
   installing the new file.
6. It always verifies and refreshes the installed scheduler runtime.

For an existing dependency list, enter `-` at the dependency prompt to remove
all dependencies. Leaving the prompt blank keeps the displayed list.

If both editing and adding are declined, the installed configuration is left
byte-for-byte unchanged while the runtime, user unit, example, documentation,
and installed-file manifest are checked and updated as needed.

To use the same edit/add workflow with **change existing services** defaulting
to yes:

```bash
./octoserat.sh --reconfigure
```

To install a prepared configuration:

```bash
./octoserat.sh --config /path/to/octoserat.conf
```

To update runtime files without prompts while preserving an existing config:

```bash
./octoserat.sh --non-interactive
```

### Complete uninstall

To stop and remove OctoSerat completely:

```bash
./octoserat.sh --uninstall
```

The manager asks for confirmation and then removes:

- `%h/.local/bin/octoserat`
- `%h/.config/systemd/user/octoserat.service`
- OctoSerat's `default.target.wants` symlink
- `%h/.config/octoserat/`, including config backups
- `%h/.local/state/octoserat/`
- `%h/.local/share/doc/octoserat/`

It also runs `systemctl --user disable --now octoserat.service`, resets the unit's
failed state when present, and reloads the user manager. It does not delete or
modify any managed primary or dependency unit files.

For non-interactive removal:

```bash
./octoserat.sh --uninstall --yes
```

## Validate and operate

Review the installed config:

```bash
${EDITOR:-nano} "$HOME/.config/octoserat/octoserat.conf"
```

Validate it:

```bash
"$HOME/.local/bin/octoserat" \
    --config "$HOME/.config/octoserat/octoserat.conf" \
    --check
```

Enable and start OctoSerat:

```bash
systemctl --user enable --now octoserat.service
```

Follow logs:

```bash
journalctl --user -u octoserat.service -f
```

Stop it:

```bash
systemctl --user stop octoserat.service
```

## Start without an interactive login

A systemd user manager normally starts when the user logs in. To allow the user
manager to start during boot and remain active without an interactive login:

```bash
loginctl enable-linger "$USER"
```

This may require administrator authorization depending on local policy, but
OctoSerat remains a user service and continues using `systemctl --user`.

## CLI

```text
Usage: octoserat [OPTIONS]

Options:
  --config FILE   Use a specific configuration
  --check         Validate and display the effective schedule
  --once          Run one primary lifecycle, then exit
  --cycles COUNT  Run COUNT primary lifecycles, then exit
  --version       Print the version
  -h, --help      Show help
```

`--once` and `--cycles` are mainly useful for controlled testing and diagnosis.
The systemd unit runs OctoSerat continuously.

## Tests

Run all tests:

```bash
make test
```

Or directly:

```bash
bash tests/run-tests.sh
```

The test suite uses fake `systemctl` implementations and does not control real
services. It covers configuration parsing, interval selection, fixed-time
calendar calculations, overnight windows, monthly missing dates, preemption,
dependency order, allow-list protection, manager installation, atomic runtime
updates, complete uninstall, non-destructive editing, append-only updates,
user-space paths, process locking, and CLI behavior.

GitHub Actions runs the 91-test suite for every pull request targeting `master`.
