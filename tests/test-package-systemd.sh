#!/usr/bin/env bash
# Integration test for a disposable VM with systemd as PID 1.
# Requires root. Installs and purges the supplied package and creates one user.
set -Eeuo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 && $# == 1 ]] || die "usage: sudo bash $0 /path/to/octoserat.deb"
[[ $(cat /proc/1/comm) == systemd ]] || die "a booted systemd VM is required"
deb=$(realpath "$1")
[[ $(dpkg-deb -f "$deb" Package) == octoserat ]] || die "expected the octoserat package"
[[ $(dpkg-deb -f "$deb" Architecture) == all ]] || die "expected an architecture-independent package"
version=$(dpkg-deb -f "$deb" Version)
# Refuse to disturb an installed package or its residual configuration.
[[ -z $(dpkg-query -W -f='${db:Status-Abbrev}' octoserat 2>/dev/null) ]] || die "octoserat is already known to dpkg; use a clean VM"

work=$(mktemp -d)
user=octoserat-test
home=/home/$user
if id "$user" >/dev/null 2>&1 || [[ -e $home ]]; then
    rmdir "$work"
    die "$user or $home already exists"
fi
export DEBIAN_FRONTEND=noninteractive
useradd -m -s /bin/bash "$user"
uid=$(id -u "$user")
as_user() {
    runuser -u "$user" -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state" TZ=UTC "$@"
}
ctl() { as_user systemctl --user "$@"; }
cleanup() {
    local rc=$?
    trap - EXIT
    set +e
    if (( rc )); then
        journalctl -b --no-pager "_UID=$uid" -n 120
        dpkg-query -W octoserat
    fi
    apt-get -qy purge octoserat >/dev/null 2>&1
    loginctl disable-linger "$user"
    loginctl terminate-user "$user"
    systemctl stop "user@$uid.service"
    userdel -r "$user"
    rm -rf -- "$work"
    exit "$rc"
}
trap cleanup EXIT
trap 'echo "Package integration test failed at line $LINENO" >&2' ERR

loginctl enable-linger "$user"
systemctl start "user@$uid.service"
for ((i=0; i<50; i++)); do
    ctl show-environment >/dev/null 2>&1 && break
    sleep 0.2
done
ctl show-environment >/dev/null
# Hosted images set the runner account's session variables system-wide.
# Give services spawned by the disposable manager their own login environment.
ctl set-environment HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
    XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" XDG_STATE_HOME="$home/.local/state" TZ=UTC
as_user systemd-run --user --wait --pipe --quiet /usr/bin/systemctl --user show-environment > "$work/manager-environment"
grep -Fxq "XDG_RUNTIME_DIR=/run/user/$uid" "$work/manager-environment"

# First test a clean install and a rotation using the exact candidate artifact.
chmod 0755 "$work"
install -m 0644 "$deb" "$work/release.deb"
apt-get -qy install "$work/release.deb"
[[ $(dpkg-query -W -f='${Version}' octoserat) == "$version" ]]
[[ $(as_user bash -c 'command -v octoserat') == /usr/bin/octoserat ]]
unit=octoserat.service
ctl daemon-reload
[[ $(realpath "$(ctl show --value -p FragmentPath "$unit")") == /usr/lib/systemd/user/"$unit" ]]
[[ $(ctl is-enabled "$unit" || :) == disabled ]]
[[ $(ctl is-active "$unit" || :) == inactive ]]
[[ ! -e "$home/.config/octoserat/octoserat.conf" ]]

# These real oneshot services record the order in which systemd executes them.
unitdir=$home/.config/systemd/user
as_user mkdir -p "$unitdir"
for name in first second helper clock; do
    as_user tee "$unitdir/$name.service" >/dev/null <<UNIT
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'echo start-$name >> %h/events'
ExecStop=/bin/sh -c 'echo stop-$name >> %h/events'
UNIT
done
# Like Octork, this unit runs one local command and exits on its own. The
# timestamps belong to the service, independently of the scheduler's logs.
as_user tee "$unitdir/pulse.service" >/dev/null <<'UNIT'
[Service]
Type=exec
ExecStart=/bin/sh -ec 'date +%%s >> %h/pulse.log; sleep 1; date +%%s >> %h/pulse.log'
Restart=no
UNIT
ctl daemon-reload
config=$home/.config/octoserat/octoserat.conf
# Direct commands operate on the disposable account's real schedule. Use a
# future window so restarting the scheduler here cannot launch any work.
start=$(date -u -d '10 minutes' +%T)
end=$(date -u -d '20 minutes' +%T)
later=$(date -u -d '30 minutes' +%T)
window=(--unit clock.service --schedule daily --start "$start" --end "$end")
as_user octoserat add "${window[@]}" --dry-run
[[ ! -e $config ]] || die "dry run installed a schedule"
as_user octoserat add "${window[@]}"
as_user octoserat add --unit first.service --run 1s --off 10s
as_user octoserat update --unit first.service --run 2s
as_user octoserat disable --unit first.service
as_user octoserat list --json | jq -e '
    map(.unit) == ["clock.service", "first.service"]
    and .[0].enabled == true and .[1].enabled == false
    and .[1].run == "2s" and .[1].off == "10s"' >/dev/null
as_user octoserat enable --unit first.service
as_user octoserat show --unit first.service --json | jq -e '
    .unit == "first.service" and .enabled == true' >/dev/null
as_user octoserat remove --unit first.service
if as_user octoserat show --unit first.service >/dev/null 2>&1; then
    die "removed service still present in schedule"
fi
as_user octoserat list > "$work/list.txt"
grep -Fq 'clock.service' "$work/list.txt"
[[ $(ctl is-active "$unit" || :) == inactive ]] || die "CLI unexpectedly started scheduler"
cp "$config" "$work/before.conf"
printf 'n\nn\n' | as_user octoserat configure
cmp "$work/before.conf" "$config"

ctl start "$unit"
scheduler_id=$(ctl show -P InvocationID "$unit")
[[ $scheduler_id =~ ^[0-9a-f]{32}$ ]]
as_user octoserat update --unit clock.service --end "$later" --dry-run
as_user octoserat update --unit clock.service --end "$end"
cmp "$work/before.conf" "$config"
[[ $(ctl show -P InvocationID "$unit") == "$scheduler_id" ]] || die "dry run or no-op restarted scheduler"
as_user octoserat update --unit clock.service --end "$later"
ctl is-active --quiet "$unit"
[[ $(ctl show -P InvocationID "$unit") != "$scheduler_id" ]] || die "changed schedule was not applied"
as_user octoserat show --unit clock.service --json | jq -e --arg start "$start" --arg later "$later" '
    .unit == "clock.service" and .enabled == true
    and .start == $start and .end == $later' >/dev/null
as_user octoserat --check
ctl stop "$unit"
[[ ! -e $home/events ]] || die "a future window unexpectedly started a demo service"

# The only other entry is a window ten minutes away. A single cycle must
# return promptly after the service exits, without waiting out the grace time.
due=$(( $(date +%s) + 5 ))
trigger=$(date -u -d "@$due" +%T)
as_user octoserat add --unit pulse.service --schedule daily --trigger "$trigger"
as_user octoserat --check
as_user timeout --kill-after=5s 20s octoserat --once
released=$(date +%s)
mapfile -t pulse < "$home/pulse.log"
(( ${#pulse[@]} == 2 )) || die "expected exactly one complete trigger"
(( pulse[0] >= due && pulse[1] > pulse[0] )) || die "trigger fired early or service did not finish"
(( released - pulse[1] <= 5 )) || die "completed trigger held the scheduler slot"
[[ $(ctl show -P ActiveState pulse.service) == inactive ]]

# The foreground process has exited. Start the packaged scheduler and then
# restart it while this same occurrence is still eligible for late delivery.
ctl start "$unit"
sleep 2
ctl is-active --quiet "$unit"
ctl restart "$unit"
sleep 2
ctl is-active --quiet "$unit"
(( $(date +%s) < due + 60 )) || die "restart test missed the trigger grace period"
ctl stop "$unit"
[[ $(wc -l < "$home/pulse.log") == 2 ]] || die "scheduler startup replayed a completed trigger"
[[ ! -e $home/events ]] || die "a future window ran alongside the trigger"
printf 'One trigger completed, released the slot and survived scheduler restart without replay.\n'

write_schedule() { as_user tee "$home/project.conf" >/dev/null; }
configure() { as_user octoserat configure --config "$home/project.conf"; }
write_schedule <<'CONFIG'
octoserat_service --unit first.service --run 1s --off 10s --dependencies helper.service
octoserat_service --unit second.service --run 1s --off 10s
CONFIG
configure
[[ $(stat -c %a "$config") == 600 ]]
cmp "$home/project.conf" "$config"
[[ $(ctl is-active "$unit" || :) == inactive ]]

as_user octoserat --check
# Exercise man-db and bash-completion through normal package discovery paths.
as_user env MANPAGER=cat MANWIDTH=80 man octoserat > "$work/man.txt"
grep -Fq octoserat_timed_service "$work/man.txt"
as_user bash --noprofile --norc -s <<'COMPLETION'
cd "$HOME" || exit 1
source /usr/share/bash-completion/bash_completion || exit 1
# The framework's default completion function discovers packages on demand.
spec=$(complete -p -D) || exit 1
[[ $spec =~ -F[[:space:]]+([^[:space:]]+) ]] || exit 1
"${BASH_REMATCH[1]}" octoserat || :
spec=$(complete -p octoserat) || exit 1
[[ $spec =~ -F[[:space:]]+([^[:space:]]+) ]] || exit 1
handler=${BASH_REMATCH[1]}
check_completion() {
    local expected=$1 item
    shift
    COMP_WORDS=("$@")
    COMP_CWORD=$(($# - 1))
    COMP_LINE="${COMP_WORDS[*]}"
    COMP_POINT=${#COMP_LINE}
    COMPREPLY=()
    "$handler" octoserat "${COMP_WORDS[COMP_CWORD]}" "${COMP_WORDS[COMP_CWORD-1]}"
    for item in "${COMPREPLY[@]}"; do
        [[ $item != "$expected" ]] || return 0
    done
    printf 'Missing completion %s for %s\n' "$expected" "$COMP_LINE" >&2
    return 1
}
check_completion configure octoserat con || exit 1
check_completion --version octoserat --ver || exit 1
check_completion project.conf octoserat configure --config project.c || exit 1
COMPLETION
as_user timeout 30 octoserat --cycles 2
expected=$'start-helper\nstart-first\nstop-first\nstop-helper\nstart-second\nstop-second'
[[ $(cat "$home/events") == "$expected" ]] || die "unexpected service rotation: $(cat "$home/events")"

# Exercise the installed coordinator and real systemd user manager. The
# shorter run must finish while the longer one still owns the shared helper.
write_schedule <<'CONFIG'
octoserat_stage --id B --name "Background jobs"
octoserat_service --unit first.service --run 2s --off 10s --dependencies helper.service
octoserat_service --unit second.service --run 5s --off 7s --stage B --dependencies helper.service --sync-with first.service
CONFIG
configure
as_user octoserat stage list --json | jq -e '.[1].id == "B" and .[1].name == "Background jobs"' >/dev/null
as_user truncate -s0 "$home/events"
as_user timeout 25 octoserat --once
mapfile -t overlap < "$home/events"
[[ ${#overlap[@]} == 6 && ${overlap[0]} == start-helper && ${overlap[5]} == stop-helper ]] ||
    die "shared helper did not enclose both runs: ${overlap[*]}"
[[ $(printf '%s\n' "${overlap[1]}" "${overlap[2]}" | sort) == $'start-first\nstart-second' ]] ||
    die "linked services did not overlap: ${overlap[*]}"
[[ ${overlap[3]} == stop-first && ${overlap[4]} == stop-second ]] || die "unexpected stop order: ${overlap[*]}"

# A service stop must also clean up all active stages and their shared helper.
as_user truncate -s0 "$home/events"
ctl start "$unit"
for ((i=0; i<80; i++)); do
    if ctl is-active --quiet first.service && ctl is-active --quiet second.service; then break; fi
    sleep 0.1
done
ctl is-active --quiet first.service
ctl is-active --quiet second.service
ctl stop "$unit"
for name in first second helper; do
    [[ $(ctl is-active "$name.service" || :) == inactive ]] || die "$name left running on shutdown"
done
[[ $(tail -1 "$home/events") == stop-helper ]] || die "shutdown failed to stop the helper last"

apt-get -qy purge octoserat
cmp "$home/project.conf" "$config"

# Exercise a real upgrade from the most recent published version below this
# candidate. Selecting a strictly older version also permits release reruns.
bash scripts/configure-vdm-apt.sh
apt-get -q -o APT::Update::Error-Mode=any update
source_url=${VDM_PACKAGES_URL:-https://get.vastdevelopmentmethod.com}
source_url=${source_url%/}/api/packages/octoleo/debian
previous=
while read -r available; do
    if dpkg --compare-versions "$available" lt "$version"; then
        previous=$available
        break
    fi
done < <(apt-cache madison octoserat | awk -v url="$source_url" '$5 == url {print $3}' | sort -Vu -r)
[[ -n $previous ]] || die "no earlier release of octoserat in $source_url"
apt-get -qy install "octoserat=$previous"
[[ $(dpkg-query -W -f='${Version}' octoserat) == "$previous" ]]
[[ $(as_user octoserat --version) == "OctoSerat $previous" ]]

# Configure a currently active fixed-time window. No interval may run while
# the clock service owns the slot; keep it active during upgrade and removal.
start=$(date -u -d '10 minutes ago' +%H:%M)
end=$(date -u -d '10 minutes' +%H:%M)
write_schedule <<CONFIG
octoserat_service --unit first.service --run 1s --off 10s
octoserat_timed_service --unit clock.service --schedule daily --start $start --end $end
CONFIG
configure
as_user truncate -s0 "$home/events"
ctl enable --now "$unit"
for ((i=0; i<50; i++)); do
    ctl is-active --quiet clock.service && break
    sleep 0.2
done
ctl is-active --quiet clock.service
[[ $(cat "$home/events") == start-clock ]] || die "interval ran during the fixed-time window"

scheduler_pid=$(ctl show -P MainPID "$unit")
clock_invocation=$(ctl show -P InvocationID clock.service)
[[ $scheduler_pid =~ ^[1-9][0-9]*$ && $clock_invocation =~ ^[0-9a-f]{32}$ ]]
ctl is-enabled --quiet "$unit"
printf 'Upgrading the running scheduler from signed OctoLeo APT release %s to %s.\n' "$previous" "$version"
apt-get -qy install "$work/release.deb"
# Compare installed checksums to the candidate even if that version also
# exists in the public feed during a rerun.
dpkg-deb --ctrl-tarfile "$work/release.deb" | tar -xOf - ./md5sums | cmp - /var/lib/dpkg/info/octoserat.md5sums
[[ $(dpkg-query -W -f='${Version}' octoserat) == "$version" ]]
[[ $(as_user octoserat --version) == "OctoSerat $version" ]]
cmp "$home/project.conf" "$config"
as_user octoserat --check
ctl is-enabled --quiet "$unit"
ctl is-active --quiet "$unit"
ctl is-active --quiet clock.service
as_user octoserat list --json | jq -e 'length == 2 and all(.[]; .stage == "A")' >/dev/null
[[ $(ctl show -P MainPID "$unit") == "$scheduler_pid" ]] || die "upgrade restarted the scheduler"
[[ $(ctl show -P InvocationID clock.service) == "$clock_invocation" ]] || die "upgrade restarted the managed unit"
[[ $(cat "$home/events") == start-clock ]] || die "upgrading interrupted the active window"

apt-get -qy remove octoserat
[[ ! -e /usr/bin/octoserat && ! -e /usr/lib/systemd/user/"$unit" ]]
[[ ! -e /usr/share/man/man1/octoserat.1.gz && ! -e /usr/share/bash-completion/completions/octoserat ]]
if ctl is-active --quiet "$unit"; then die "removed scheduler is still running"; fi
[[ $(ctl is-active clock.service || :) == inactive ]]
[[ $(cat "$home/events") == $'start-clock\nstop-clock' ]] || die "removal did not stop the managed service cleanly"
cmp "$home/project.conf" "$config"
apt-get -qy purge octoserat
cmp "$home/project.conf" "$config"
printf 'APT install, live upgrade %s -> %s, removal, and purge passed.\n' "$previous" "$version"
