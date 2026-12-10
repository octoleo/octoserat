#!/usr/bin/env bash
# Called by the package lifecycle test in its disposable VM and user account.
set -euo pipefail
[[ $EUID == 0 && $# == 2 && $2 == octoserat-test ]] || exit 2
deb=$(realpath "$1")
user=$2
home=$(getent passwd "$user" | cut -d: -f6)
uid=$(id -u "$user")
as_user() {
    runuser -u "$user" -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID HOME="$home" \
        XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" "$@"
}
ctl() { as_user systemctl --user "$@"; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'echo "Legacy migration test failed at line $LINENO" >&2' ERR
chmod 0755 "$work"
# Use the released standalone source unchanged, including its hash manifest.
git -c safe.directory="$PWD" archive 89a18145a59c5f266593a6dd10f33d9e737784c8 | tar -x -C "$work"
unitdir=$home/.config/systemd/user
link=$unitdir/default.target.wants/octoserat.service
config=$home/.config/octoserat/octoserat.conf
# This test user previously opted in to the packaged unit. Start the fixture
# with the old unit enabled at the standard per-user path.
as_user rm -f -- "$link"
printf '%s\n' 'octoserat_service --unit first.service --run 2m --off 10s' > "$work/schedule"
as_user "$work/octoserat.sh" --config "$work/schedule" --non-interactive
[[ $(as_user "$home/.local/bin/octoserat" --version) == 'OctoSerat 2.2.0' ]]
ctl enable --now octoserat.service
[[ $(readlink -f "$link") == "$unitdir/octoserat.service" ]]
apt-get -qy install "$deb"
[[ $(ctl show -P FragmentPath octoserat.service) == "$unitdir/octoserat.service" ]]
as_user /usr/bin/octoserat migrate
cmp "$config" "$work/schedule"
[[ ! -e "$home/.local/bin/octoserat" && ! -e "$unitdir/octoserat.service" ]]
[[ $(readlink -f "$link") == /usr/lib/systemd/user/octoserat.service ]]
[[ $(realpath "$(ctl show -P FragmentPath octoserat.service)") == /usr/lib/systemd/user/octoserat.service ]]
ctl is-active --quiet octoserat.service
ctl is-enabled --quiet octoserat.service
backups=("$home"/.local/state/octoserat/legacy-*)
[[ ${#backups[@]} == 1 ]]
cmp "${backups[0]}/octoserat" "$work/src/octoserat"
cmp "${backups[0]}/octoserat.service" "$work/systemd/octoserat.service"
as_user /usr/bin/octoserat migrate
ctl disable --now octoserat.service
apt-get -qy purge octoserat
cmp "$config" "$work/schedule"
printf 'Standalone 2.2.0 migration passed with a running, enabled scheduler.\n'
