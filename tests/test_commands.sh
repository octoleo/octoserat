#!/usr/bin/env bash
# Exercise the public command interface without touching a user's scheduler.
set -Eeuo pipefail

readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd)"
readonly CLI="$ROOT_DIR/src/octoserat"
source "$TEST_DIR/testlib.sh"

setup() {
    # run_test executes each test in a separate subshell.
    sandbox=$(mktemp -d)
    readonly sandbox
    trap 'rm -rf -- "${sandbox:?}"' EXIT
    export HOME="$sandbox"
    unset OCTOSERAT_CONFIG_FILE OCTOSERAT_RUNTIME_DIR OCTOSERAT_LOCK_FILE
    config="$HOME/.config/octoserat/octoserat.conf"
    calls="$HOME/systemctl.log"
    : > "$calls"
    mkdir "$HOME/bin"
    cat > "$HOME/bin/systemctl" <<'EOF_STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/systemctl.log"
case "$*" in
    '--user is-active --quiet octoserat.service') exit "${SCHEDULER_STATUS:-3}" ;;
    '--user try-restart octoserat.service') exit 0 ;;
    *) echo "Unexpected systemctl invocation: $*" >&2; exit 1 ;;
esac
EOF_STUB
    chmod +x "$HOME/bin/systemctl"
    export PATH="$HOME/bin:$PATH"
    export SCHEDULER_STATUS=3
}

cli() { "$CLI" "$@" </dev/null; }

reject() {
    local status=0
    timeout -k 1 5 "$CLI" "$@" </dev/null > "$HOME/rejected.log" 2>&1 || status=$?
    case $status in
        0) fail "unexpected success: $*" ;;
        1|2) ;;
        *) fail "unexpected failure status $status: $*" ;;
    esac
    [[ -s "$HOME/rejected.log" ]] || fail "missing diagnostic: $*"
}

backup_count() {
    find "$HOME" -type f -name 'octoserat.conf.*.bak' | wc -l
}

# Assert there is exactly one JSON document and no human-readable log lines.
json_matches() {
    local assertion=$1
    shift
    cli "$@" --json | jq -es "length == 1 and (.[0] | ($assertion))" >/dev/null
}

test_interval_and_fixed_windows() {
    setup
    cli add --unit first.service --run 2m --off 12m --max-off 15m \
        --dependencies 'helper.service db.service' --dependency-startup 5s --dependency-shutdown 3s
    cli add --unit octork-dry@sample.service --schedule daily --start 04:07 --end 04:08
    cli add --unit weekly.service --schedule weekly --day Friday --start 23:30 --end 00:01
    cli add --unit monthly.service --schedule monthly --day 31 --start 02:15:00 --end 02:15:40
    cli --check
    : > "$calls"
    json_matches 'map(.unit) == ["first.service","octork-dry@sample.service","weekly.service","monthly.service"]
        and all(.[]; .enabled == true)
        and (.[0] | .kind == "interval" and .run == "2m" and .off == "12m" and .max_off == "15m"
            and .dependencies == ["helper.service","db.service"])
        and (.[1] | .kind == "timed" and .schedule == "daily" and .start == "04:07"
            and .end == "04:08" and .dependencies == [])
        and (.[2] | .schedule == "weekly" and .day != null and .end == "00:01")
        and (.[3] | .schedule == "monthly" and (.day|tostring) == "31")' list
    json_matches '.unit == "first.service" and .enabled == true' show --unit first.service
    assert_contains "$(cli list)" 'octork-dry@sample.service'
    assert_contains "$(cli show --unit weekly.service)" 'weekly.service'
    assert_eq '' "$(<"$calls")"
}

test_recurring_triggers() {
    setup
    cli add --unit octork-dry@sample.service --trigger 03:00 --dry-run
    [[ ! -e $config ]] || fail "trigger preview wrote a schedule"
    assert_eq '' "$(<"$calls")"
    cli add --unit octork-dry@sample.service --trigger 03:00
    cli add --unit weekly.service --schedule weekly --day Friday --trigger 04:07:30 \
        --dependencies helper.service --dependency-startup 10s --dependency-shutdown 2s
    cli add --unit monthly.service --schedule monthly --day 31 --trigger 00:00
    cli --check
    json_matches 'length == 3 and all(.[];
            .kind == "timed" and .enabled and (has("start") or has("end") | not))
        and (.[0] | .schedule == "daily" and .trigger == "03:00")
        and (.[1] | .schedule == "weekly" and .day == "Friday" and .trigger == "04:07:30"
            and .dependencies == ["helper.service"] and .dependency_startup == "10s" and .dependency_shutdown == "2s")
        and (.[2] | .schedule == "monthly" and .day == "31" and .trigger == "00:00")' list
    assert_contains "$(cli list)" 'daily trigger 03:00'
    assert_contains "$(cli show --unit weekly.service)" 'weekly Friday trigger 04:07:30'
    cli disable --unit weekly.service
    cli update --unit weekly.service --trigger 07:45
    json_matches '.enabled == false and .trigger == "07:45" and .day == "Friday"
        and .dependencies == ["helper.service"]' show --unit weekly.service
    cli enable --unit weekly.service
    cli update --unit weekly.service --schedule daily --dependencies -
    json_matches '.enabled and .trigger == "07:45" and .schedule == "daily" and .day == ""
        and .dependencies == []' show --unit weekly.service
}

test_switch_between_trigger_and_window() {
    setup
    cli add --unit job.service --schedule weekly --day Monday --start 01:05 --end 01:30
    cli update --unit job.service --trigger 03:00
    json_matches '.trigger == "03:00" and .day == "Monday" and (has("start") or has("end") | not)' show --unit job.service
    assert_not_contains "$(<"$config")" '--end'
    cp "$config" "$HOME/original"
    : > "$calls"
    cli update --unit job.service --trigger 03:00
    cli update --unit job.service --start 02:00 --end 04:00 --dry-run
    reject update --unit job.service --end 03:02
    reject update --unit job.service --start 03:02
    reject update --unit job.service --trigger 03:02 --end 03:03
    reject update --unit job.service --trigger 03:02 --start 03:03
    reject update --unit job.service --trigger 03:00 --trigger 03:04
    reject update --unit job.service --trigger 24:00
    reject add --unit bad.service --trigger 03:00 --run 1m --off 10m
    reject add --unit bad.service --trigger 03:00 --schedule weekly
    reject add --unit bad.service --schedule daily
    cmp "$config" "$HOME/original"
    assert_eq '' "$(<"$calls")"
    cli update --unit job.service --start 22:00 --end 01:00
    json_matches '.start == "22:00" and .end == "01:00" and .day == "Monday"
        and (has("trigger") | not)' show --unit job.service
    assert_not_contains "$(<"$config")" '--trigger'
}

test_interval_defaults_and_dependency_removal() {
    setup
    cli add --unit worker.service --run 10s --off 15m --dependencies db.service \
        --dependency-startup 2s --dependency-shutdown 1s
    json_matches '.max_off == "15m" and .dependencies == ["db.service"]' show --unit worker.service
    cli update --unit worker.service --dependencies -
    cli --check
    json_matches '.max_off == "15m" and .run == "10s" and .dependencies == []' show --unit worker.service
    assert_not_contains "$(<"$config")" 'db.service'
}

test_partial_update_and_backup() {
    setup
    cli add --unit worker.service --run 1m --off 10m --max-off 12m --dependencies db.service
    assert_eq 700 "$(stat -c %a "${config%/*}")"
    assert_eq 600 "$(stat -c %a "$config")"
    assert_eq 0 "$(backup_count)"
    assert_not_contains "$(<"$calls")" 'restart'
    cp "$config" "$HOME/original"
    SCHEDULER_STATUS=0
    cli update --unit worker.service --run 2m
    json_matches '.run == "2m" and .off == "10m" and .max_off == "12m"
        and .dependencies == ["db.service"]' show --unit worker.service
    assert_eq 1 "$(backup_count)"
    local backup
    backup=$(find "$HOME" -type f -name '*.bak')
    cmp "$backup" "$HOME/original"
    assert_eq 600 "$(stat -c %a "$backup")"
    assert_eq 1 "$(grep -Fxc -- '--user try-restart octoserat.service' "$calls")"
    cp "$config" "$HOME/unchanged"
    : > "$calls"
    cli update --unit worker.service --run 2m
    cli enable --unit worker.service
    cmp "$config" "$HOME/unchanged"
    assert_eq 1 "$(backup_count)"
    assert_not_contains "$(<"$calls")" 'restart'
}

test_preserve_existing_shell() {
    setup
    mkdir -p "${config%/*}"
    cat > "$HOME/prefix" <<'SCHEDULE'
# The owner maintains this section by hand.
export TZ=Africa/Windhoek
octoserat_service --unit local.service --run 1m --off 15m
# End of custom section.
SCHEDULE
    cp "$HOME/prefix" "$config"
    cli add --unit daily.service --schedule daily --start 04:07 --end 04:09
    printf '\n# User notes below the new entry.\n' >> "$config"
    cli update --unit daily.service --start 04:08
    json_matches '.start == "04:08" and .end == "04:09" and .schedule == "daily"' show --unit daily.service
    cli disable --unit daily.service
    cli enable --unit daily.service
    cli remove --unit daily.service
    head -n 4 "$config" | cmp - "$HOME/prefix"
    grep -Fxq '# User notes below the new entry.' "$config"
    json_matches 'map(.unit) == ["local.service"]' list
}

test_refuse_dynamic_edit() {
    setup
    mkdir -p "${config%/*}"
    cat > "$config" <<'SCHEDULE'
for name in first second; do
    octoserat_service --unit "$name.service" --run 1m --off 10m
done
SCHEDULE
    cli --check
    cp "$config" "$HOME/original"
    reject update --unit first.service --off 20m
    reject remove --unit second.service
    cmp "$config" "$HOME/original"
    assert_eq 0 "$(backup_count)"
    assert_eq '' "$(<"$calls")"
}

test_dry_runs() {
    setup
    SCHEDULER_STATUS=0
    cli add --unit job.service --run 1m --off 9m --dry-run
    [[ ! -e "$config" ]] || fail 'dry run created a schedule'
    assert_eq '' "$(<"$calls")"
    cli add --unit job.service --run 1m --off 9m
    cp "$config" "$HOME/original"
    : > "$calls"
    cli update --unit job.service --run 2m --dry-run
    cli add --unit other.service --run 1m --off 10m --dry-run
    cli disable --unit job.service --dry-run
    cli remove --unit job.service --dry-run
    reject update --unit job.service --run 0 --dry-run
    cmp "$config" "$HOME/original"
    assert_eq '' "$(<"$calls")"
    assert_eq 0 "$(backup_count)"
    cli disable --unit job.service
    : > "$calls"
    cli enable --unit job.service --dry-run
    json_matches '.enabled == false' show --unit job.service
    assert_eq '' "$(<"$calls")"
    assert_eq 1 "$(backup_count)"
}

test_reject_bad_commands() {
    setup
    cli add --unit job.service --run 1m --off 9m --dependencies helper.service
    cp "$config" "$HOME/original"
    : > "$calls"
    reject add --unit job.service --run 2m --off 9m
    reject add --unit helper.service --run 1m --off 9m
    reject add --unit full.service --run 1m --off 0
    reject add --unit bad.service --schedule daily --start 01:00
    reject add --unit bad.service --schedule weekly --start 01:00 --end 02:00
    reject add --unit bad.service --schedule daily --start 01:00 --end 02:00 --run 30s
    reject add --unit bad.service --schedule daily --start 24:00 --end 02:00
    reject update --unit job.service --run
    reject update --unit job.service --unknown 1
    reject update --unit job.service --max-off 1s
    reject update --unit job.service --dependencies job.service
    reject show --unit missing.service
    reject remove --unit missing.service
    reject disable --unit
    reject enable
    reject remove --unit job.service --unknown
    cmp "$config" "$HOME/original"
    assert_eq 0 "$(backup_count)"
    assert_eq '' "$(<"$calls")"
}

test_concurrent_additions() {
    setup
    local first_pid second_pid
    cli add --unit one.service --run 1m --off 9m &
    first_pid=$!
    cli add --unit two.service --run 1m --off 9m &
    second_pid=$!
    wait "$first_pid"
    wait "$second_pid"
    json_matches 'map(.unit) | sort == ["one.service", "two.service"]' list
    assert_eq 1 "$(backup_count)"
}

test_reenable_checks_capacity() {
    setup
    cli add --unit one.service --run 5m --off 1m
    cli disable --unit one.service
    cli add --unit two.service --run 5m --off 1m
    cp "$config" "$HOME/original"
    reject enable --unit one.service
    cmp "$config" "$HOME/original"
    json_matches 'map(.enabled) == [false, true]' list
}

test_disabled_wizard_and_last_removal() {
    setup
    cli add --unit job.service --run 1m --off 10m --max-off 11m
    cli disable --unit job.service
    cli --check
    json_matches 'length == 1 and .[0].enabled == false' list
    : > "$calls"
    reject --once
    assert_eq '' "$(<"$calls")"
    reject add --unit job.service --run 1m --off 10m
    # Confirm editing and accept defaults, including the disabled state.
    printf 'y\n\n\n\n\n\n\n\nn\ny\n' | "$CLI" configure
    json_matches '.enabled == false and .max_off == "11m"' show --unit job.service
    cli enable --unit job.service
    json_matches '.enabled == true' show --unit job.service
    cli remove --unit job.service
    json_matches '. == []' list
    cli --check
    reject --once
    cli add --unit next.service --schedule daily --start 03:00 --end 03:01
    json_matches 'map(.unit) == ["next.service"]' list
}

test_isolate_shell_state_and_preserve_noops() {
    setup
    mkdir -p "${config%/*}"
    cat > "$config" <<'SCHEDULE'
export TZ=Africa/Windhoek
dry=0
action=remove
json=0
octoserat_service --unit custom.service --run 2m --off 10m
SCHEDULE
    cp "$config" "$HOME/original"
    SCHEDULER_STATUS=0
    cli update --unit custom.service --run 2m
    cli update --unit custom.service --run 3m --dry-run
    cli add --unit demo.service --schedule daily --start 03:00 --end 03:01 --dry-run
    json_matches '.[0].unit == "custom.service"' list
    cmp "$config" "$HOME/original"
    assert_eq '' "$(<"$calls")"
    assert_eq 0 "$(backup_count)"
    printf 'return 0\n' >> "$config"
    cp "$config" "$HOME/original"
    reject add --unit ignored.service --run 1m --off 15m
    cmp "$config" "$HOME/original"
}

test_stage_registry() {
    setup
    json_matches '. == [{"id":"A","name":"","units":[]}]' stage list
    cli stage add --dry-run --name 'Preview only'
    [[ ! -e $config ]] || fail 'stage preview wrote a schedule'
    cli stage add --name 'Office "A" \ West'
    cli stage rename --id A --name 'Display group'
    json_matches 'map(.id) == ["A","B"] and .[1].name == "Office \"A\" \\ West"' stage list
    cli add --unit job.service --stage B --trigger 08:00
    json_matches '.stage == "B" and .stage_name == "Office \"A\" \\ West" and .sync_with == ""' show --unit job.service
    cp "$config" "$HOME/previous"
    : > "$calls"
    cli stage rename --id B --name 'Office "A" \ West'
    cli stage rename --id B --name 'Replacement' --dry-run
    reject stage rename --id C --name 'Unknown'
    reject stage rename --id B --name $'line\nbreak'
    reject stage add --id C
    reject stage add --name
    reject stage list --dry-run
    reject stage add --json
    cmp "$HOME/previous" "$config"
    assert_eq '' "$(<"$calls")"
    cli stage rename --id B --name -
    json_matches '.[1].name == "" and .[1].units == ["job.service"]' stage list
    cli update --unit job.service --stage Z
    cli remove --unit job.service
    cli stage add
    json_matches 'map(.id) == ["A","B","Z","AA"] and all(.[]; .units == [])' stage list
}

test_service_stage_and_sync() {
    setup
    mkdir -p "${config%/*}"
    cat > "$HOME/original" <<'SCHEDULE'
# Custom settings and comments remain intact.
export TZ=Africa/Windhoek
octoserat_service --unit left.service --run 2m --off 8m
SCHEDULE
    cp "$HOME/original" "$config"
    json_matches '.[0].stage == "A" and .[0].stage_name == ""' list
    cli update --unit left.service --stage A --sync-with -
    assert_eq 0 "$(backup_count)"
    cli stage rename --id A --name 'First screen'
    head -n 3 "$config" | cmp - "$HOME/original"
    cli add --unit right.service --stage B --run 3m --off 7m --sync-with left.service
    cli disable --unit right.service
    cli update --unit right.service --stage C
    json_matches '.enabled == false and .stage == "C" and .sync_with == "left.service"' show --unit right.service
    json_matches 'any(.[]; .id == "C" and .units == ["right.service"])' stage list
    cli enable --unit right.service
    cp "$config" "$HOME/previous"
    : > "$calls"
    reject update --unit right.service --stage A
    reject update --unit right.service --sync-with missing.service
    reject update --unit right.service --stage a
    reject remove --unit left.service
    cli update --unit right.service --stage A --sync-with - --dry-run
    cmp "$config" "$HOME/previous"
    assert_eq '' "$(<"$calls")"
    cli update --unit right.service --stage A --sync-with -
    json_matches '.stage == "A" and .stage_name == "First screen" and .sync_with == ""' show --unit right.service
    cli add --unit window.service --stage B --schedule daily --start 06:00 --end 08:00
    cli add --unit trigger.service --stage C --trigger 06:00:00 --sync-with window.service
    json_matches '.stage == "C" and .trigger == "06:00:00" and .sync_with == "window.service"' show --unit trigger.service
    reject update --unit trigger.service --trigger 09:00
    cli update --unit window.service --end 09:00
    json_matches '.stage == "B" and .end == "09:00"' show --unit window.service
}

test_preserve_dynamic_stages() {
    setup
    mkdir -p "${config%/*}"
    cat > "$config" <<'SCHEDULE'
label='Variable name'
octoserat_stage --id B --name "$label"
return 0
SCHEDULE
    cp "$config" "$HOME/original"
    reject stage rename --id B --name Other
    reject stage add
    cmp "$config" "$HOME/original"
    assert_eq 0 "$(backup_count)"
    assert_eq '' "$(<"$calls")"
}

run_test "stage labels, JSON, validation, dry runs and identifiers after Z" test_stage_registry
run_test "stage moves and links survive edits and disabled services" test_service_stage_and_sync
run_test "dynamic stage declarations and unreachable changes are preserved" test_preserve_dynamic_stages
run_test "CLI adds interval and fixed services and reports JSON" test_interval_and_fixed_windows
run_test "CLI adds and edits daily, weekly and monthly triggers" test_recurring_triggers
run_test "switching between triggers and windows requires explicit timing" test_switch_between_trigger_and_window
run_test "interval max-off defaults to off and dependency removal clears delays" test_interval_defaults_and_dependency_removal
run_test "partial updates back up once and reload only on change" test_partial_update_and_backup
run_test "unrelated custom configuration survives edits" test_preserve_existing_shell
run_test "dynamic declarations are never silently rewritten" test_refuse_dynamic_edit
run_test "dry runs validate without writing or contacting systemd" test_dry_runs
run_test "malformed options and invalid schedules preserve existing entries" test_reject_bad_commands
run_test "concurrent writers do not lose either addition" test_concurrent_additions
run_test "re-enabling an entry rechecks interval capacity" test_reenable_checks_capacity
run_test "wizard retains disabled entries and CLI supports final removal" test_disabled_wizard_and_last_removal
run_test "schedule variables cannot override dry-run, JSON or trigger a no-op reload" test_isolate_shell_state_and_preserve_noops
finish_tests
