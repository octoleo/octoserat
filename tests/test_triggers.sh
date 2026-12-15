#!/usr/bin/env bash
# Calendar and admission tests use a synthetic clock and a private state directory.
set -Eeuo pipefail
export TZ=Africa/Windhoek
readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$TEST_DIR/testlib.sh"
source "$TEST_DIR/../src/octoserat"
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT

setup_trigger() {
    reset_configuration
    RUNTIME_DIR=$(mktemp -d "$root/job.XXXXXXXX")
    LOCK_FILE="$RUNTIME_DIR/daemon.lock"
    calls="$RUNTIME_DIR/calls"
    : > "$calls"
    due=$(date -d '2026-12-15 03:00:00' +%s)
    clock=$due
    now_epoch() { printf '%s\n' "$clock"; }
    sleep_for() { clock=$((clock + $1)); }
    systemctl() { printf '%s\n' "$*" >> "$calls"; }
    octoserat_timed_service --unit job.service --schedule daily --trigger 03:00 "$@"
    validate_configuration
}

test_parser() {
    local args
    for args in '--trigger 24:01' '--trigger 00:01:60' '--trigger 03:00 --end 04:00' \
        '--trigger 03:00 --start 01:00' '--trigger 03:00 --start 01:00 --end 04:00' \
        '--trigger 03:00 --trigger 04:00' '--start 03:00 --end 03:00:00'; do
        reset_configuration
        if octoserat_timed_service --unit job.service --schedule daily $args; then
            fail "accepted invalid timing" "$args"
        fi
    done
}

test_calendar() {
    setup_trigger
    assert_eq "$(date -u -d '2026-12-15 01:00:00' +%s)" "$(timed_next_start job.service "$((due-1))")"
    octoserat_timed_service --unit weekly.service --schedule weekly --day Tuesday --trigger 03:00:00
    octoserat_timed_service --unit monthly.service --schedule monthly --day 31 --trigger 03:00
    assert_eq "$((due+7*86400))" "$(timed_next_start weekly.service "$due")"
    assert_eq "$(date -d '2027-03-31 03:00' +%s)" \
        "$(timed_next_start monthly.service "$(date -d '2027-01-31 03:00' +%s)")"
    assert_contains "$(print_schedule)" trigger
    [[ ! -e $RUNTIME_DIR/triggers ]] || fail "inspection claimed a trigger"
}

test_grace() {
    setup_trigger
    if active_timed_service "$((due-1))"; then fail "premature trigger"; fi
    assert_eq "job.service|$due|$((due+60))|$due" "$(active_timed_service "$due")"
    assert_contains "$(active_timed_service "$((due+59))")" job.service
    if active_timed_service "$((due+60))"; then fail "stale trigger"; fi
    assert_eq "$((due+86400))" "$(next_timed_dispatch_after "$((due+60))")"
}

test_dependencies() {
    setup_trigger --dependencies 'one.service two.service' --dependency-startup 10s --dependency-shutdown 3s
    clock=$((due-15))
    assert_eq "$((due-10))" "$(next_timed_dispatch_after "$clock")"
    run_scheduler 1
    assert_eq "$((due+3))" "$clock" "release immediately after service and cooldown"
    assert_eq $'--user start one.service\n--user start two.service\n--user --wait start -- job.service\n--user stop two.service\n--user stop one.service' \
        "$(tail -n 5 "$calls")"
    if active_timed_service "$clock"; then fail "claimed occurrence is still active"; fi
}

test_restart() {
    setup_trigger
    (run_scheduler 1)
    # The next process starts one second later inside the same minute. A
    # deterministic clock jumps straight to its next eligible trigger.
    clock=$((due+1))
    run_scheduler 1
    assert_eq "$((due+86400))" "$clock"
    assert_eq 2 "$(grep -c -- '--wait start -- job.service' "$calls")"
    assert_eq 600 "$(stat -c %a "$RUNTIME_DIR/triggers/job.service")"
    if active_timed_service "$due"; then fail "clock rewind replayed a job"; fi
}

test_concurrent_times() {
    setup_trigger
    octoserat_timed_service --unit other.service --schedule weekly --day tue --trigger 03:00
    validate_configuration
    run_scheduler 2
    assert_eq $'--user --wait start -- job.service\n--user --wait start -- other.service' \
        "$(grep -- '--wait start' "$calls")"
    assert_eq "$due" "$clock"
}

test_failed_attempt() {
    setup_trigger --dependencies helper.service
    systemctl() {
        printf '%s\n' "$*" >> "$calls"
        [[ $2 != --wait ]]
    }
    if run_timed_lifecycle job.service "$due" "$((due+60))"; then fail "failure lost"; fi
    if active_timed_service "$((due+1))"; then fail "failed start replayed"; fi
    assert_eq '--user stop helper.service' "$(tail -1 "$calls")"
    assert_eq '' "$CURRENT_PRIMARY"
}

test_no_state_no_dispatch() {
    setup_trigger
    mkdir -m 700 "$RUNTIME_DIR/triggers"
    printf '%s\n' invalid > "$RUNTIME_DIR/triggers/job.service"
    if active_timed_service "$due"; then fail "invalid state allowed replay"; fi
    if run_timed_lifecycle job.service "$due" "$((due+60))"; then fail "unrecorded start"; fi
    assert_eq '' "$(cat "$calls")"
}

test_midnight() {
    setup_trigger
    octoserat_timed_service --unit late.service --schedule daily --trigger 23:59:55
    validate_configuration
    clock=$(date -d '2026-12-16 00:00:05' +%s)
    assert_contains "$(active_timed_service "$clock")" "late.service|$((clock-10))|"
}

run_test "triggers and start/end windows are mutually exclusive" test_parser
run_test "local triggers follow daily, weekly and monthly calendars" test_calendar
run_test "only admit triggers during the first 60 seconds" test_grace
run_test "announce a trigger, wait for local completion and stop helpers in reverse" test_dependencies
run_test "persist claims across scheduler processes, tolerate clock rewind" test_restart
run_test "independent simultaneous triggers run sequentially" test_concurrent_times
run_test "failed primary is cleaned up without a second attempt" test_failed_attempt
run_test "damaged state fails closed" test_no_state_no_dispatch
run_test "trigger grace covers a midnight boundary" test_midnight
finish_tests
