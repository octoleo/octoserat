#!/usr/bin/env bash
# Run the production coordinator with a controlled clock and a deterministic
# queue of systemd completions. No calls reach a real user manager.
set -Eeuo pipefail
export TZ=UTC
readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$TEST_DIR/testlib.sh"
source "$TEST_DIR/../src/octoserat"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

simulate() {
    reset_configuration
    RUNTIME_DIR=$(mktemp -d "$tmp/run.XXXXXXXX")
    LOCK_FILE=$RUNTIME_DIR/daemon.lock
    epoch=$(date -u -d '2026-12-15 00:00:00' +%s)
    clock=$epoch
    serial=0 events='' waits=0
    declare -gA finish=() duration=()
    now_epoch() { echo "$clock"; }
    normalize_units() { :; }
    cancel_client() {
        local pid=${PENDING[$1]:-}
        [[ -n $pid ]] || return 0
        unset 'PENDING[$1]' 'CLIENT[$pid]' 'ACTION[$pid]'
    }
    launch_client() {
        local target=$1 action=$2
        assert_allowed_unit "$target" || return 1
        [[ -z ${PENDING[$target]+x} ]] || fail "overlapping operations for $target"
        events+="$((clock-epoch)) $action $target"$'\n'
        ((serial+=1))
        CLIENT[$serial]=$target ACTION[$serial]=$action PENDING[$target]=$serial
        finish[$serial]=$((clock + ${duration[$action:$target]:-0}))
    }
    wait_for_event() {
        local wake=$next_wake pid next=''
        ((++waits < 100)) || fail "run loop did not finish" "$events"
        for pid in "${!CLIENT[@]}"; do
            if ((wake == 0 || finish[$pid] <= wake)); then
                wake=${finish[$pid]} next=$pid
            fi
        done
        ((wake >= clock)) || fail "no future wakeup" "$events"
        clock=$wake now=$wake
        if [[ -n $next ]]; then client_finished "$next" 0; fi
    }
}

expect_event() {
    grep -Fxq -- "$*" <<< "$events" || fail "expected $*" "$events"
}

test_independent() {
    simulate
    octoserat_service --unit alpha.service --run 4 --off 20
    octoserat_service --unit beta.service --run 3 --off 10
    octoserat_service --unit other.service --stage B --run 12 --off 20
    validate_configuration
    run_scheduler 3
    expect_event 0 start alpha.service
    expect_event 0 start other.service
    expect_event 4 stop alpha.service
    expect_event 4 start beta.service
    expect_event 7 stop beta.service
    expect_event 12 stop other.service
    assert_eq 0 "${#OWNER[@]}"
}

test_sync_repeat() {
    simulate
    octoserat_service --unit short.service --run 2 --off 8 --dependencies 'helper.service a.service' --dependency-startup 2
    octoserat_service --unit long.service --stage B --run 5 --off 5 --sync-with short.service \
        --dependencies 'helper.service b.service' --dependency-startup 1 --dependency-shutdown 1
    validate_configuration
    run_scheduler 2
    expect_event 0 start helper.service
    expect_event 0 start a.service
    expect_event 1 start b.service
    for t in 2 12; do
        expect_event "$t" start short.service
        expect_event "$t" start long.service
        expect_event "$((t+2))" stop short.service
        expect_event "$((t+5))" stop long.service
        expect_event "$((t+6))" stop helper.service
    done
    assert_eq 2 "$(grep -c ' start helper.service' <<< "$events")"
    assert_eq 2 "$(grep -c ' stop helper.service' <<< "$events")"
    assert_eq 0 "${#USERS[@]}"
}

test_cross_stage_takeover() {
    simulate
    octoserat_service --unit slow.service --run 15 --off 45 --dependencies helper.service --dependency-shutdown 6
    octoserat_service --unit peer.service --stage B --run 20 --off 40 --sync-with slow.service --dependencies helper.service
    octoserat_timed_service --unit window.service --schedule daily --start 00:00:05 --end 00:00:12
    octoserat_timed_service --unit pulse.service --stage B --schedule daily --trigger 00:00:18
    duration[trigger:pulse.service]=9
    validate_configuration
    run_scheduler 3
    expect_event 0 start slow.service
    expect_event 0 start peer.service
    expect_event 5 stop slow.service
    expect_event 5 start window.service
    expect_event 12 stop window.service
    expect_event 18 stop peer.service
    expect_event 18 stop helper.service
    expect_event 18 trigger pulse.service
    assert_eq 27 "$((clock-epoch))"
}

test_independent_trigger() {
    simulate
    octoserat_timed_service --unit wait.service --schedule daily --trigger 00:00
    duration[trigger:wait.service]=100
    octoserat_timed_service --unit queued.service --schedule daily --trigger 00:00
    octoserat_service --unit other.service --stage C --run 5 --off 2
    validate_configuration
    run_scheduler 3
    expect_event 0 trigger wait.service
    expect_event 0 start other.service
    expect_event 7 start other.service
    assert_not_contains "$events" queued.service
    assert_eq 100 "$((clock-epoch))"
}

test_calendar_group() {
    simulate
    octoserat_timed_service --unit daily.service --schedule daily --trigger 00:00:10 --stage B \
        --dependencies help.service --dependency-startup 5 --sync-with window.service
    octoserat_timed_service --unit window.service --schedule daily --start 00:00:10 --end 00:00:30
    octoserat_timed_service --unit next.service --schedule daily --trigger 00:00:12 --stage B
    duration[trigger:daily.service]=4
    validate_configuration
    run_scheduler 2
    expect_event 5 start help.service
    expect_event 10 trigger daily.service
    expect_event 10 start window.service
    expect_event 14 stop help.service
    expect_event 14 trigger next.service
    expect_event 30 stop window.service
    if trigger_pending daily.service "$((epoch+10))"; then fail 'linked trigger was not claimed'; fi
    # A restart inside both the window and grace time cannot replay this group.
    clock=$((epoch + 15))
    events=''
    run_stages 1
    expect_event 86410 trigger daily.service
    expect_event 86410 start window.service
    assert_eq 1 "$(grep -c ' start window.service' <<< "$events")"
}

test_blocked_link() {
    simulate
    octoserat_service --unit first.service --run 10 --off 20
    octoserat_service --unit a.service --run 3 --off 17 --max-off 25
    octoserat_service --unit b.service --stage B --run 4 --off 16 --sync-with a.service
    octoserat_service --unit c.service --stage C --run 2 --off 1 --max-off 2
    validate_configuration
    run_scheduler 6
    expect_event 0 start first.service
    expect_event 9 start c.service
    expect_event 10 start a.service
    expect_event 10 start b.service
    assert_eq 1 "$(grep -c ' start b.service' <<< "$events")"
}

test_warmup_interruption() {
    simulate
    octoserat_service --unit one.service --run 5 --off 20 --dependencies help.service --dependency-startup 5
    octoserat_service --unit two.service --stage B --run 5 --off 20 --sync-with one.service
    octoserat_timed_service --unit clock.service --stage B --schedule daily --start 00:00:02 --end 00:00:08
    validate_configuration
    run_scheduler 2
    expect_event 2 stop help.service
    expect_event 2 start clock.service
    expect_event 8 start help.service
    expect_event 13 start one.service
    expect_event 13 start two.service
    assert_eq 1 "$(grep -c ' start one.service' <<< "$events")"
}

test_pending_helper_takeover() {
    simulate
    octoserat_service --unit one.service --run 5 --off 20 --dependencies help.service
    octoserat_service --unit two.service --stage B --run 5 --off 20 --sync-with one.service
    octoserat_timed_service --unit clock.service --schedule daily --start 00:00:02 --end 00:00:08
    duration[start:help.service]=10
    validate_configuration
    run_scheduler 1
    expect_event 0 start help.service
    expect_event 2 stop help.service
    expect_event 2 start clock.service
    expect_event 8 stop clock.service
    assert_not_contains "$events" ' start one.service'
    assert_not_contains "$events" ' start two.service'
}

# Exercise real child processes and cleanup too. Neither a failed linked
# start nor its peer may leave a primary running or leak the shared helper.
test_failed_client() {
    local home output
    home=$(mktemp -d "$tmp/failure.XXXXXXXX")
    cat > "$home/systemctl" <<'STUB'
#!/usr/bin/env bash
[[ $1 == --user ]] || exit 2
echo "$2 ${!#}" >> "$HOME/actions"
if [[ $2 == start && ${!#} == broken.service ]]; then exit 7; fi
STUB
    chmod +x "$home/systemctl"
    cat > "$home/schedule" <<'SCHEDULE'
octoserat_service --unit working.service --run 1m --off 1m --dependencies shared.service
octoserat_service --unit broken.service --run 1m --off 1m --dependencies shared.service --stage B --sync-with working.service
SCHEDULE
    if output=$(PATH="$home:$PATH" HOME="$home" timeout 12 "$TEST_DIR/../src/octoserat" \
        --config "$home/schedule" --once 2>&1); then fail 'lost failed systemctl start'; fi
    assert_contains "$output" 'start failed for broken.service (systemctl exit 7)'
    assert_eq 1 "$(grep -c '^start shared.service$' "$home/actions")"
    assert_eq 2 "$(grep -c '^stop working.service$' "$home/actions")" 'normalization and cleanup'
    assert_eq 2 "$(grep -c '^stop broken.service$' "$home/actions")" 'normalization and cleanup'
    assert_eq 'stop shared.service' "$(tail -1 "$home/actions")"
}

run_test 'failed linked start unwinds all managed units and helpers' test_failed_client
run_test 'pending helper cannot block a timed takeover' test_pending_helper_takeover
run_test 'independent stages overlap, each keeps its own rotation' test_independent
run_test 'linked repeat, overlapping helpers and independent stop delays' test_sync_repeat
run_test 'fixed-time priority and trigger takeovers stay on their own stage' test_cross_stage_takeover
run_test 'a long trigger does not block a separate stage' test_independent_trigger
run_test 'linked window and trigger start together and respect persisted claims' test_calendar_group
run_test 'a link waits for both stages while unrelated rotations continue' test_blocked_link
run_test 'takeover during warm-up defers the whole linked start' test_warmup_interruption
finish_tests
