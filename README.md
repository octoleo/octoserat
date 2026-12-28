# OctoSerat

OctoSerat is a Bash scheduler for **systemd user services**. Each **stage**
runs one primary service at a time. Interval services rotate on that stage.
A **window** reserves the stage until its end time. A **trigger** runs a
job that exits on its own. Both take priority over intervals on their stage.

Different stages can work in parallel. [Link selected services](#synchronize-selected-starts)
when they need to start together. In 4.0.0, every existing schedule continues
on **Stage A** without any changes to the file.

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

The wizard offers intervals, fixed windows and triggers. To add a trigger,
choose **3**, enter the unit and press Enter to accept Stage A. Set the
recurrence, time and any dependencies. Review the proposed schedule and
confirm the save. The wizard stores the validated schedule in
`~/.config/octoserat/octoserat.conf`. Enable only the scheduler. Leave the
managed primary units disabled and remove competing timers or other triggers
if OctoSerat should have exclusive control.

| Task | Command |
| --- | --- |
| Follow scheduler activity | `journalctl --user -fu octoserat.service` |
| Edit or add declarations | `octoserat configure` |
| See stages and assigned services | `octoserat stage list` |
| Validate the current configuration | `octoserat --check` |
| Apply a manual file edit to a running scheduler | `systemctl --user try-restart octoserat.service` |
| Stop scheduling now | `systemctl --user stop octoserat.service` |
| Stop now and disable automatic startup | `systemctl --user disable --now octoserat.service` |

A systemd user manager normally starts at login. If an account should run
its enabled user units from boot and after logout, run
`loginctl enable-linger "$USER"`. This changes the account-wide behavior. Your system may require
administrator authorization.

## Manage one service from the command line

Run these commands as the service owner. You can preview a daily 03:00
trigger for an existing Octork dry-run task named `sample`.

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

**Saving a change restarts an active scheduler.** This interrupts all stages
and may immediately start a due trigger or open window. An inactive
scheduler stays inactive. OctoSerat validates the whole schedule, makes a
private backup of the previous file and replaces it atomically. Unchanged
entries need no backup or restart. For custom Bash files, direct edits
target a single literal declaration and preserve the surrounding lines.
Edit dynamic declarations in the source file if the command refuses them.

## Organize services into stages

Put services that must never run together on the same stage. For example,
two dashboards sharing a screen can rotate on Stage A. A report on Stage B
can run while either dashboard is visible. A scheduled report interrupts
only the rotation on B.

Stages use permanent uppercase IDs (`A`, `B`, … `Z`, `AA`, `AB`, …).
Names are optional display labels. Renaming a stage leaves its ID, service
assignments and links intact. In the wizard, press Enter to keep the suggested
stage, enter another ID to move a service, type `+` to create the next stage,
or type `rename A` to change A's name.

Suppose `report.service` is already on Stage A and you want to move it
to a new stage. The next ID is B if A is your only stage. Check
`octoserat stage list` for the assigned ID before applying the move.

```bash
octoserat stage rename --id A --name "Dashboards"
octoserat stage add --name "Reports"
octoserat stage list
octoserat update --unit report.service --stage B --dry-run
octoserat update --unit report.service --stage B
octoserat --check
```

Use `--stage` with any interval, window or trigger. An omitted stage defaults
to A on creation. On update, omitted fields retain their current values.
Moves preserve the schedule and must pass capacity and link checks.
Use `octoserat stage rename --id B --name -` to clear the display name.

`octoserat stage list --json` returns an array of stages with `id`, `name`
and `units`, including disabled entries. Service `list` and `show` JSON
include `stage`, `stage_name` and `sync_with`. An empty name or outgoing
link is represented by an empty string.

### Synchronize selected starts

To start two services together, give **one** of them a `--sync-with` link to
the other primary unit. Here is a complete example for the schedule file.

```bash
octoserat_stage --id A --name "Dashboards"
octoserat_stage --id B --name "Reports"

octoserat_service --unit display.service --stage A --run 1m --off 9m --max-off 11m
octoserat_service --unit report.service --stage B --run 3m --off 7m --max-off 9m \
    --sync-with display.service
octoserat_timed_service --unit summary.service --stage B --schedule daily --trigger 03:00
```

Both interval services can repeat every 10 to 12 minutes. OctoSerat waits
for both stages, prepares dependencies and issues concurrent start requests.
Systemd and the units determine the exact startup times. The display stops
after one minute and the report after three. At 03:00 the independent
trigger can interrupt the report without stopping the display. If a stage
is busy, the next linked start may have to wait.

Start requests go to systemd together. Systemd can still accept one and
reject another. If a service operation fails, OctoSerat stops managed
primaries across the scheduler before releasing their helpers and exits
with an error. The packaged scheduler restarts after five seconds. A
trigger already recorded for this occurrence stays claimed.

- **Intervals** need a common repeat period. Each permits a range from
  `run + off` to `run + max-off`. The ranges must overlap for the entire
  group. For a fixed period, subtract each run duration from that period to
  find its off time.
- **Windows and triggers** can share a start when they have the same
  recurrence, day and start time. Each window keeps its own end time and
  each trigger finishes when its job exits. All members must still be
  eligible after warm-up. If any window has closed or a trigger is at least
  60 seconds late, the group skips that occurrence. An interval cannot be
  linked to a window or trigger.
- **Groups** can span more than two stages. A link from C's service to B's
  service joins the same group if B is linked to A. A group may contain only
  one primary per stage. Unlinked services keep their own schedules.

As a separate example, these two entries start together every Friday at
18:00. The export job releases B when it finishes. The dashboard on A keeps
its window until 18:30.

```bash
octoserat_timed_service --unit dashboard.service --stage A \
    --schedule weekly --day Friday --start 18:00 --end 18:30
octoserat_timed_service --unit export.service --stage B \
    --schedule weekly --day Friday --trigger 18:00 --sync-with dashboard.service
```

In the wizard, enter the other unit at the **Start with another service**
prompt. Press Enter to keep the default or type `-` to clear the link.
For existing interval entries, preview adding or clearing a link on the
command line. Remove `--dry-run` to apply the chosen change.

```bash
octoserat update --unit report.service --sync-with display.service --dry-run
octoserat update --unit report.service --sync-with - --dry-run
```

Clearing a link affects only the entry that stores it. Before removing a
service, clear any links pointing to it. Links to a disabled service are dormant.
Its enabled peers can run independently, and enabling it restores the links
after validation.

## Upgrade or uninstall with APT

```bash
sudo apt update
sudo apt install --only-upgrade octoserat
```

Upgrades preserve user schedules, backups and the running scheduler. The
4.0.0 scheduler assigns every entry without `--stage` to A when reading the
file, including paused services, fixed windows and triggers. No migration
command is needed. Run `octoserat --check` to verify the assignments. To
start using the new version, choose a suitable break and run
`systemctl --user try-restart octoserat.service` in that account.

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
single scheduler per account to coordinate its stages and shared dependencies.
Leave project units disabled when OctoSerat schedules them.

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

- At most one primary service runs on each stage at a time.
- Every service operation uses `systemctl --user`.
- Only units declared as primaries or dependencies may be controlled.
- Managed units are started and stopped, never enabled or disabled.
- One interval service, one fixed-time service, or any mixture is valid.
- Triggers and windows take priority over interval rotation on their own stage.
- Dependencies start in declaration order and stop in reverse order. Shared
  helpers stay active through the last user's shutdown delay.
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

The scheduler requires Bash 5.1 or newer, a systemd user manager, `flock` and
GNU core utilities. APT resolves the package dependencies.

## Configuration format

OctoSerat sources the configuration as Bash code under the scheduling user's
identity. Import only trusted files. The wizard installs a private copy with
mode `0600`. A configuration can mix `octoserat_service` and
`octoserat_timed_service` declarations. Use `octoserat_stage --id B` to
declare an empty stage and add `--name "Reports"` to label it. Assigning
`--stage B` to a service also creates B if needed. The manager wraps paused
entries in `octoserat_disabled` and records an intentionally cleared
schedule with `octoserat_empty`. A blank file is invalid.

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

If a fixed-time service takes over this stage, the interval primary stops
and releases its dependencies immediately. OctoSerat skips the normal
interval dependency-shutdown delay. A dependency still in use on another
stage stays active.

### Interval options

| Option | Required | Meaning |
|---|---:|---|
| `--unit` | Yes | Primary systemd user service |
| `--stage` | No | Stage ID, defaults to `A` |
| `--sync-with` | No | Interval primary on another stage to start with |
| `--run` | Yes | Primary active duration |
| `--off` | Yes | Preferred time between primary stop and next dispatch |
| `--max-off` | No | Maximum-off dispatch deadline; defaults to `--off` |
| `--dependencies` | No | Ordered, space-separated user-service list |
| `--dependency-startup` | No | Warm-up time before starting the primary |
| `--dependency-shutdown` | No | Delay before stopping dependencies |

## Fixed-time services

Fixed-time services take priority over interval services on the same stage.
They use the scheduler's local clock and can repeat daily, weekly, or monthly.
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
job can hold its stage indefinitely. OctoSerat imposes no global time limit.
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
| `--stage` | No | Stage ID, defaults to `A` |
| `--sync-with` | No | Window or trigger on another stage with the same recurrence and start |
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

When a trigger or window needs to begin dependency warm-up, the following
steps apply to its stage.

1. The current interval primary is stopped.
2. Its dependencies are released immediately in reverse order.
3. The fixed service dependency lifecycle begins.
4. Interval rotation on this stage resumes after the fixed lifecycle completes.

If a takeover interrupts a linked group during warm-up, the group waits
for another opportunity to start together. Once the primaries have started,
only the one on the affected stage yields. The others keep running.

A long window or trigger job may cause interval services to exceed their
configured `--max-off` value. The scheduler logs overdue interval deadlines
when normal rotation resumes.

When a stage becomes available, the first eligible timed service in
declaration order takes it. A linked group uses the position of its first
member and requires all of its stages. Another open window can run for
the remaining time. A waiting trigger can expire while the slot is busy.
Allow for each job's runtime and dependency delays when spacing out jobs.

## Interval selection

For each independent interval service, OctoSerat calculates the following
times on its stage.

```text
eligible dispatch = last stop + preferred off - dependency startup
dispatch deadline = last stop + maximum off - dependency startup
```

OctoSerat follows the same steps on each stage.

1. Consider interval services whose eligible dispatch time has passed.
2. Select the earliest dispatch deadline.
3. Resolve equal deadlines by top-to-bottom interval config order.
4. Wait for the next eligible service or fixed-time takeover if nothing
   can start yet.

For a linked group, the latest preferred start among its members determines
eligibility and the earliest maximum-off deadline sets priority. OctoSerat
subtracts the longest warm-up from both times. If a winning group is waiting
for another interval to finish, it can hold a participating stage idle so
the linked services get a chance to start together.

All duration calculations use Bash integer arithmetic.

### Startup behavior

OctoSerat starts with these steps.

1. Load and validate the configuration.
2. Stop only enabled schedule entries and their dependencies to establish
   a clean starting state.
3. Check each stage for eligible triggers and windows, including dependency warm-up.
4. Start the first eligible timed service on each stage that has one.
5. Otherwise select that stage's first interval service immediately.
   A linked start requires all participating stages to be ready.
6. Use normal deadline selection after the first interval lifecycle on that stage.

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

OctoSerat calculates interval capacity separately for each stage. Each
unlinked interval contributes `slot / period` using these durations.

```text
slot   = dependency startup + run + dependency shutdown
period = run + maximum off
```

For linked intervals, each stage reserves the longest dependency startup
in the group, its own run time and its own dependency shutdown time. The
period is the shortest `run + max-off` in the group.

OctoSerat rejects a stage whose total exceeds 100%. This estimate cannot
guarantee every deadline. Timed work and waiting for a linked stage may
delay intervals. Windows and triggers are excluded from the percentage.

## Command reference

Read the installed manual with `man octoserat`. With standard Bash
completion enabled, type `octoserat ` and press Tab twice to see actions and
options.

| Command | Effect |
| --- | --- |
| `octoserat` | Run the configured schedule in the foreground |
| `octoserat stage list [--json]` | Show stage IDs, names and assigned services |
| `octoserat stage add [--name NAME]` | Create the next stage with an optional display name |
| `octoserat stage rename --id ID --name NAME` | Change a label or use `-` to clear it |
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
| `octoserat --once`, `octoserat --cycles COUNT` | Limit starts across all stages, counting a linked group as one start, then wait for started work to finish |
| `octoserat --help`, `octoserat --version` | Show available options or the installed version |

## Development and distribution

From a checkout with Bash 5.1 or newer, Make and the Debian package-building tools,
run the commands below. The JSON tests also need `jq` at test time.

```bash
make check
make test
make deb
```

`src/octoserat` is the entry point and `systemd/octoserat.service` is its
user unit. Bash regression tests cover stage assignments, synchronized
starts, interval and fixed-time scheduling, preemption, dependency order,
locking and configuration editing. CI also exercises the installed package
with a real systemd user manager. Packaging changes must preserve the same
scheduling rules.

### Roadmap

| Platform | Packaging and compatibility work |
| --- | --- |
| Ubuntu 24.04 and 26.04 | Build a Debian-format package, test installation and removal on both Ubuntu releases, and publish through the signed OctoLeo APT feed. |
| Debian | Test supported Debian releases with their systemd and Bash versions, then publish to Debian-specific suites. Do not add an Ubuntu suite to Debian. |
| Arch Linux and other systemd distributions | Add a native package recipe, use that distribution's user-unit and documentation directories, and run the same scheduler and package lifecycle tests. |
| Distributions using another init system | Identify an equivalent per-user service manager and its scope, dependency and start/stop behavior before adding a backend. The current runtime requires `systemctl --user`. |
