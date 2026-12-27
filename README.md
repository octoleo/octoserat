# OctoSerat

OctoSerat is a Bash scheduler for **systemd user services**. It gives the
configured primary services one execution slot. Interval services rotate in
that slot. Daily, weekly and monthly schedules take priority. Use a
**trigger** for a job that exits on its own or a **window** to reserve the
slot from a start time to an end time.

## Install on Ubuntu

The [OctoLeo APT repository](https://get.vastdevelopmentmethod.com/octoleo/-/packages)
publishes the Debian package `octoserat` for these Ubuntu releases.

| Ubuntu | APT suite | Component |
| --- | --- | --- |
| 24.04 LTS | `noble` | `main` |
| 26.04 LTS | `resolute` | `main` |

If you already receive OctoVault, OctoShield or another package from this
OctoLeo feed on this machine, use the existing source. For a new machine,
follow the [OctoLeo repository setup guide](https://get.vastdevelopmentmethod.com/assets/install.html?owner=octoleo)
and select the suite for your installed Ubuntu release. Verify the repository
key's full primary fingerprint against the
[reviewed fingerprint](https://github.com/octoleo/octoserat/blob/master/.github/vdm-apt-fingerprint),
`D7AACCAC6EDB97EF1906EB46248D29AAC16BBD7F`, and use the source's
`Signed-By` keyring. From a trusted source checkout,
`sudo bash scripts/configure-vdm-apt.sh` performs the same enrollment and
checks that fingerprint before installing the key. The Bash package is
architecture-independent. We test installation on Ubuntu amd64.

Even for a package marked `all`, use the native architecture shown by
`dpkg --print-architecture`. On amd64, check the OctoLeo entry in
`/etc/apt/sources.list.d/` to avoid requests for the `i386` index.
Keep the existing suite and keyring and use only one source.

- In the website’s `.sources` block, add `Architectures: amd64` above `Signed-By:` if missing.
- In `gitea.list`, put `arch=amd64` before `signed-by=` inside the brackets on the OctoLeo line.

```bash
sudo apt update
apt-cache policy octoserat
sudo apt install octoserat
octoserat --version
```

The candidate shown by `apt-cache policy` should come from
`get.vastdevelopmentmethod.com/api/packages/octoleo/debian` for your suite.
APT installs the command at `/usr/bin/octoserat` and makes the user unit
available. Each account chooses its own schedule and when to start it.
Installation does not start any managed service.

## Configure and start your first schedule

Run the wizard below or [add a service directly](#manage-one-service-from-the-command-line)
in a login session **as the user who owns the services**.
Use `systemctl --user list-unit-files --type=service` to find the exact name of
your project's unit. If you have no unit yet, the [five-second example](#use-octoserat-in-a-project)
lets you try the scheduler with a harmless service.

```bash
octoserat configure
octoserat --check
systemctl --user daemon-reload
systemctl --user enable --now octoserat.service
systemctl --user status octoserat.service
```

The wizard offers intervals, fixed windows and triggers. Choose **3** for
a trigger, then enter the unit, recurrence, time and any dependencies.
The wizard saves the validated schedule in
`~/.config/octoserat/octoserat.conf`. Enable only the scheduler. Leave the
managed primary units disabled and remove competing timers or other triggers
if OctoSerat should have exclusive control.

| Task | Command |
| --- | --- |
| Follow scheduler activity | `journalctl --user -fu octoserat.service` |
| Edit or add declarations | `octoserat configure` |
| Validate the current configuration | `octoserat --check` |
| Apply a manual file edit to a running scheduler | `systemctl --user try-restart octoserat.service` |
| Stop scheduling now | `systemctl --user stop octoserat.service` |
| Stop now and disable automatic startup | `systemctl --user disable --now octoserat.service` |

A systemd user manager normally starts at login. If an account should run
its enabled user units from boot and after logout, run
`loginctl enable-linger "$USER"`. This changes the account-wide behavior. Your system may require
administrator authorization.

## Manage one service from the command line

Run these commands as the service owner. For example, with OctoSerat 3.2.0
you can preview a daily 03:00 trigger for an existing Octork dry-run task
named `sample`.

```bash
octoserat add --unit octork-dry@sample.service --trigger 03:00 --dry-run
```

`--dry-run` validates the proposed configuration without saving it or
contacting systemd. Remove that flag to save the trigger. The
`octork-dry@` unit itself performs an Octork dry run when scheduled.

On `add`, a trigger defaults to `--schedule daily`. For weekly or monthly
triggers, set both `--schedule` and `--day`. To switch an existing timed
entry to a trigger, supply `--trigger` to `update`. To switch back to a
window, supply both `--start` and `--end`. These examples preview each
change independently.

```bash
octoserat add --unit report.service --schedule weekly --day Friday --trigger 07:30 --dry-run
octoserat add --unit archive.service --schedule monthly --day 5 --trigger 01:00:30 --dry-run
octoserat update --unit octork-dry@sample.service --trigger 03:15 --dry-run
octoserat update --unit octork-dry@sample.service --start 03:00 --end 03:01 --dry-run
```

For interval rotation, supply `--run` and `--off`. To change only the
duration, provide just that field to `update`.

```bash
octoserat add --unit indexer.service --run 1m --off 10m
octoserat update --unit indexer.service --run 2m
octoserat show --unit indexer.service --json
octoserat list
```

Each primary unit can appear once, including disabled entries. Use distinct
instances for different schedules. To remove helpers and their delays, pass
`--dependencies -` to `update`. Interval and fixed-time options cannot be mixed.
Use the wizard to switch between interval and fixed-time scheduling.

**Saving a change restarts an active scheduler.** This interrupts its
current cycle and may immediately start a due trigger or open window. An inactive
scheduler stays inactive. OctoSerat validates the whole schedule, makes a
private backup of the previous file and replaces it atomically. Unchanged
entries need no backup or restart. For custom Bash files, direct edits
target a single literal declaration and preserve the surrounding lines.
Edit dynamic declarations in the source file if the command refuses them.

## Upgrade or uninstall with APT

```bash
sudo apt update
sudo apt install --only-upgrade octoserat
```

Upgrades preserve user schedules and backups. To run the newly installed
version immediately, choose a suitable point to interrupt that user's current
cycle and run `systemctl --user try-restart octoserat.service` in that account.

For a permanent uninstall, each account that enabled the scheduler should
first run the first command below in its own login session. An administrator
then removes the shared package.

```bash
systemctl --user disable --now octoserat.service
sudo apt remove octoserat
```

APT stops running instances of the packaged user service on removal, subject
to local service policy. Removing the package alone leaves per-user enablement
links intact, so a reinstall can reuse them. Use `sudo apt purge octoserat`
if you also want dpkg to clear its residual package configuration. Both
operations leave each user's schedule, backups and project unit files in place. To erase a personal schedule and its backups,
the owner can remove `~/.config/octoserat/` after saving anything still needed.
Keep the APT source and its signing key if you use other OctoLeo packages.

## Use OctoSerat in a project

Ship a normal systemd user unit with your project and document its schedule
declaration. Users can add it to their existing OctoSerat schedule. Keep a
single scheduler per account so that all configured primaries share the same
slot. Do not independently enable project units that OctoSerat will schedule.

The [worked example](examples/project) includes a user unit running
`/usr/bin/sleep infinity` and an interval declaration that stops it after
five seconds. From a normal user session on a fresh installation, run one
cycle without changing the user's saved schedule or enabling either service.

```bash
demo=/usr/share/doc/octoserat/examples/project
systemctl --user --runtime link "$demo/octoserat-demo.service"
systemctl --user daemon-reload
octoserat --config "$demo/schedule.conf" --check
octoserat --config "$demo/schedule.conf" --once
journalctl --user -u octoserat-demo.service -n 10 --no-pager
```

The foreground command logs the selection, start and stop, then exits.
The runtime link disappears when the user's runtime directory is removed.
On an account already running OctoSerat, use only `--check` to inspect the
example. The scheduler lock prevents starting a second rotation.

## Core guarantees

Within the configuration owned by OctoSerat:

- Only one configured primary service is started at a time.
- Every service operation uses `systemctl --user`.
- Only units declared as primaries or dependencies may be controlled.
- Managed units are started and stopped, never enabled or disabled.
- One interval service, one fixed-time service, or any mixture is valid.
- Triggers and windows take priority over interval rotation.
- Dependencies start in declaration order and stop in reverse order.
- The scheduler uses one process lock, preventing duplicate OctoSerat daemons.

The managed services should remain disabled and normally stopped. OctoSerat
must be their only scheduler. A separate process or user command that starts a
managed service can bypass scheduler-level exclusivity.

Systemd still honors relationships declared inside the managed unit files,
including `Requires=`, `Wants=`, `PartOf=`, `BindsTo=`, `ExecStart=`, and
`ExecStop=`. OctoSerat cannot prevent those native unit relationships from
starting or stopping additional services.

## Installed files

| Purpose | Location |
| --- | --- |
| Shared command | `/usr/bin/octoserat` |
| Packaged systemd user unit | `/usr/lib/systemd/user/octoserat.service` |
| Documentation and example files | `/usr/share/doc/octoserat/` |
| User schedule and configuration backups | `~/.config/octoserat/` |
| Per-user scheduler lock | `~/.local/state/octoserat/daemon.lock` |
| Last trigger attempt per unit | `~/.local/state/octoserat/triggers/` |

The scheduler requires Bash 5 or newer, a systemd user manager, `flock` and
GNU core utilities. APT resolves the package dependencies.

## Configuration format

OctoSerat sources the configuration as Bash code under the scheduling user's
identity. Import only trusted files. The wizard installs a private copy with
mode `0600`. A configuration can mix any number of `octoserat_service` and
`octoserat_timed_service` declarations. The manager wraps paused entries in
`octoserat_disabled` and records an intentionally cleared schedule with
`octoserat_empty`. A blank file is invalid.

`octoserat disable` and `octoserat enable` affect only the schedule. They
leave systemd's enablement settings alone. If all entries are disabled or
removed, the running scheduler stays idle. With no enabled entries,
`--once` and `--cycles` report an error.

Run `octoserat configure` to change a schedule. The wizard offers the current
values as defaults, lets you append new declarations and validates the whole
configuration before replacing it. Type `-` at the dependency-list prompt to
remove existing dependencies. Changed configurations are backed up before
replacement. If a changed schedule is saved while OctoSerat is active, the
wizard restarts that scheduler. An inactive scheduler stays inactive. To
import a prepared configuration as the user's default, use
`octoserat configure --config FILE`. To inspect a file without installing it,
use `octoserat --config FILE --check`.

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
the scheduler process's local clock and can repeat daily, weekly, or monthly.
The system timezone applies unless the process has a `TZ` override.
`octoserat --check` shows the local time, zone and UTC offset of the current
invocation. The background scheduler may have a different environment.

To keep the schedule on Central Africa Time on a UTC server, run
`systemctl --user edit octoserat.service` and add the following override.

```ini
[Service]
Environment=TZ=Africa/Windhoek
```

Preview the clock with `TZ=Africa/Windhoek octoserat --check`. Apply the
override at a suitable break with
`systemctl --user try-restart octoserat.service`. This setting covers every
trigger and window, leaving the server's system timezone unchanged.

### Trigger a job that exits on its own

Use `--trigger` in place of `--start` and `--end`. A daily trigger saved by
the wizard or CLI uses this configuration syntax.

```bash
octoserat_timed_service \
    --unit "octork-dry@sample.service" \
    --schedule daily \
    --trigger 03:00
```

OctoSerat starts dependencies early for their configured warm-up. When
the local service exits, OctoSerat waits for any dependency shutdown delay,
stops the helpers and releases the slot. For a live Octork task, the local
command finishes after submitting the request. The scheduler never waits
for the remote GitHub workflow. A window reserves the entire period even
if the service exits early.

Use a finite service with `Restart=no` and `RemainAfterExit=no`. A stuck
job can hold the slot indefinitely. OctoSerat imposes no global time limit.
For a per-unit limit, set `RuntimeMaxSec=` for `Type=exec` or
`TimeoutStartSec=` for `Type=oneshot` in the unit's `[Service]` section.

**Missed and interrupted triggers.** A trigger can start less than 60
seconds after its scheduled time. For 03:00:00, the last eligible second
is 03:00:59. At 03:01:00 the scheduler skips it. This grace period only
limits how late a job can start. The job may run longer.

Before asking systemd to start the primary, OctoSerat records the scheduled
local date and time for that unit. Keep the same state directory across
restarts so each occurrence is attempted at most once. A failed or uncertain
start gets no automatic retry. Inspect the user journal and any remote run
history before retrying manually.

### Daily window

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
| `--trigger` | Trigger only | Local time to start a finite service |
| `--start` | Window only | Local 24-hour primary start time |
| `--end` | Window only | Local 24-hour primary end time |
| `--dependencies` | No | Ordered, space-separated user-service list |
| `--dependency-startup` | No | How long before primary start dependencies begin |
| `--dependency-shutdown` | No | Delay after primary stop before dependencies stop |

Time values use `HH:MM` or `HH:MM:SS`. Start and end may not be equal.
Use `octoserat show --unit NAME.service --json` or `octoserat list --json`
to inspect saved triggers. Each trigger has `"kind": "timed"` and a
`trigger` field.

## Priority and overlap behavior

Triggers and fixed windows take priority over intervals.

When a fixed-time dependency-dispatch boundary is reached:

1. The current interval primary is stopped.
2. Its dependencies are stopped immediately in reverse order.
3. The fixed service dependency lifecycle begins.
4. No interval service starts until the fixed lifecycle has completed.

A long window or trigger job may cause interval services to exceed their
configured `--max-off` value. The scheduler logs overdue interval deadlines
when normal rotation resumes.

When the slot becomes available, the first eligible timed service in
declaration order takes it. Another window that is still open can run for
the remaining time. A waiting trigger can expire while the slot is busy.
Allow for each job's runtime and dependency delays when spacing out jobs.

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
2. Stops only enabled schedule entries and their dependencies to establish a clean
   starting state.
3. Checks for eligible triggers and windows, including dependency warm-up.
4. Starts the first eligible timed service's lifecycle.
5. Otherwise starts the first interval declaration immediately.
6. Uses normal deadline selection after the first interval lifecycle.

With only fixed-time declarations and no eligible service, OctoSerat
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
windows and triggers are excluded from this percentage because they suspend
interval guarantees.

## Command reference

Read the installed manual with `man octoserat`. With standard Bash
completion enabled, type `octoserat ` and press Tab twice to see actions and
options.

| Command | Effect |
| --- | --- |
| `octoserat` | Run the configured schedule in the foreground |
| `octoserat add --unit NAME.service` | Add an interval, window or trigger using the timing options above |
| `octoserat update --unit NAME.service` | Edit the specified fields of one entry |
| `octoserat disable --unit NAME.service` | Pause a schedule entry and retain its settings |
| `octoserat enable --unit NAME.service` | Resume a paused entry after validation |
| `octoserat remove --unit NAME.service` | Delete one entry from the schedule |
| `octoserat list [--json]` | List all entries in order, optionally as a JSON array |
| `octoserat show --unit NAME.service [--json]` | Inspect an entry, optionally as a JSON object |
| `octoserat configure` | Create, edit or extend the current user's schedule |
| `octoserat configure --reconfigure` | Offer to edit existing declarations by default |
| `octoserat configure --non-interactive` | Validate and preserve an existing default schedule without opening the wizard |
| `octoserat configure --config FILE` | Validate a trusted configuration and install it for the current user |
| `octoserat --check` | Validate and print the schedule without controlling services |
| `octoserat --config FILE` | Use a specific schedule for this invocation |
| `octoserat --once`, `octoserat --cycles COUNT` | Run one or a specified number of primary lifecycles and exit |
| `octoserat --help`, `octoserat --version` | Show available options or the installed version |

## Development and distribution

From a checkout with Bash, Make and the Debian package-building tools,
run the commands below. The JSON tests also need `jq` at test time.

```bash
make check
make test
make deb
```

`src/octoserat` implements the scheduler and `systemd/octoserat.service` is
its user unit. The repository includes Bash regression tests for interval and
fixed-time scheduling, preemption, dependency order, locking and configuration
editing. CI also exercises the installed package with a real systemd user
manager. Packaging changes must preserve the same scheduling rules.

### Roadmap

| Platform | Packaging and compatibility work |
| --- | --- |
| Ubuntu 24.04 and 26.04 | Build a Debian-format package, test installation and removal on both Ubuntu releases, and publish through the signed OctoLeo APT feed. |
| Debian | Test supported Debian releases with their systemd and Bash versions, then publish to Debian-specific suites. Do not add an Ubuntu suite to Debian. |
| Arch Linux and other systemd distributions | Add a native package recipe, use that distribution's user-unit and documentation directories, and run the same scheduler and package lifecycle tests. |
| Distributions using another init system | Identify an equivalent per-user service manager and its scope, dependency and start/stop behavior before adding a backend. The current runtime requires `systemctl --user`. |
