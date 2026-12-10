# OctoSerat

OctoSerat is a Bash scheduler for **systemd user services**. It gives the
configured primary services one execution slot. Interval services rotate in
that slot. A daily, weekly, or monthly fixed-time service can take over the
slot and return it to the rotation when its window ends.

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
checks that fingerprint before installing the key. The Bash package is architecture-independent. The tested
APT installation path uses the Ubuntu amd64 index.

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

**Coming from the standalone installer?** Follow
[the migration steps](#migrate-a-standalone-installation) before using the
new command. A copy in `~/.local/bin` can take precedence over the APT one.

## Configure and start your first schedule

Run the following in a login session **as the user who owns the services**.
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

The wizard asks for an interval or fixed-time schedule, the primary unit, its
timings and any dependencies. It saves the validated schedule in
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

## Migrate a standalone installation

The standalone runtime reported 2.2.0. **3.0.0 is the first APT release**
and uses the same scheduling declarations and configuration path. Install the APT package, then run these commands once as each account
that used the former installer.

```bash
/usr/bin/octoserat migrate
hash -r
command -v octoserat
/usr/bin/octoserat --check
systemctl --user cat octoserat.service
```

Using the absolute path for migration bypasses the old command in
`~/.local/bin`. Migration handles the previous installer’s command and user
unit, which would otherwise shadow their packaged counterparts. It checks
the old installed-file manifest and backs up recognized files under
`~/.local/state/octoserat/legacy-*`. It preserves user enablement and
restarts a running legacy user unit to load its packaged replacement. Choose
a suitable break in your schedule before migrating. Review any reported
mismatch before moving local customizations. Keep your existing
configuration, backups and project units. **Do not run the old installer's
`--uninstall` command** to switch to APT, as it deletes user configuration.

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

## Installed files

| Purpose | Location |
| --- | --- |
| Shared command | `/usr/bin/octoserat` |
| Packaged systemd user unit | `/usr/lib/systemd/user/octoserat.service` |
| Documentation and example files | `/usr/share/doc/octoserat/` |
| User schedule and configuration backups | `~/.config/octoserat/` |
| Per-user scheduler lock | `~/.local/state/octoserat/daemon.lock` |

The scheduler requires Bash 5 or newer, a systemd user manager, `flock` and
GNU core utilities. APT resolves the package dependencies.

## Configuration format

OctoSerat sources the configuration as Bash code under the scheduling user's
identity. Import only trusted files. The wizard installs a private copy with
mode `0600`. A configuration can mix any number of `octoserat_service` and
`octoserat_timed_service` declarations, with at least one primary service.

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

## Command reference

Read the installed manual with `man octoserat`. With standard Bash
completion enabled, type `octoserat ` and press Tab twice to see actions and
options.

| Command | Effect |
| --- | --- |
| `octoserat` | Run the configured schedule in the foreground |
| `octoserat configure` | Create, edit or extend the current user's schedule |
| `octoserat configure --reconfigure` | Offer to edit existing declarations by default |
| `octoserat configure --non-interactive` | Validate and preserve an existing default schedule without opening the wizard |
| `octoserat configure --config FILE` | Validate a trusted configuration and install it for the current user |
| `octoserat migrate` | Switch a previous standalone installation to the packaged files |
| `octoserat --check` | Validate and print the schedule without controlling services |
| `octoserat --config FILE` | Use a specific schedule for this invocation |
| `octoserat --once`, `octoserat --cycles COUNT` | Run one or a specified number of primary lifecycles and exit |
| `octoserat --help`, `octoserat --version` | Show available options or the installed version |

## Development and distribution

From a checkout with Bash, Make and the Debian package-building tools:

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
