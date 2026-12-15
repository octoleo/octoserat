#!/usr/bin/env bash

set -Eeuo pipefail
export TZ=UTC

readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd)"
source "${TEST_DIR}/testlib.sh"
source "${ROOT_DIR}/src/octoserat"

setup_two_services() {
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 50s --max-off 200s
    octoserat_service --unit beta.service --run 10s --off 50s --max-off 250s
    validate_configuration
}

test_earliest_deadline_wins() {
    local result unit wait
    setup_two_services
    SERVICE_LAST_STOP[alpha.service]=900
    SERVICE_LAST_STOP[beta.service]=800
    result="$(select_next_service 1000)"
    IFS='|' read -r unit wait <<< "$result"
    assert_eq beta.service "$unit"
    assert_eq 0 "$wait"
}

test_declaration_order_breaks_deadline_tie() {
    local result unit wait
    setup_two_services
    SERVICE_LAST_STOP[alpha.service]=900
    SERVICE_LAST_STOP[beta.service]=850
    result="$(select_next_service 1000)"
    IFS='|' read -r unit wait <<< "$result"
    assert_eq alpha.service "$unit"
}

test_none_eligible_returns_wait() {
    local result unit wait
    setup_two_services
    SERVICE_LAST_STOP[alpha.service]=1000
    SERVICE_LAST_STOP[beta.service]=1020
    result="$(select_next_service 1010)"
    IFS='|' read -r unit wait <<< "$result"
    assert_eq '' "$unit"
    assert_eq 40 "$wait"
}

test_dependency_warmup_is_dispatched_early() {
    local result unit wait
    reset_configuration
    octoserat_service \
        --unit alpha.service --run 10s --off 100s --max-off 120s \
        --dependencies helper.service --dependency-startup 5s
    validate_configuration
    SERVICE_LAST_STOP[alpha.service]=1000
    result="$(select_next_service 1095)"
    IFS='|' read -r unit wait <<< "$result"
    assert_eq alpha.service "$unit"
}

test_initialize_schedule_makes_all_entries_eligible() {
    local result unit wait
    setup_two_services
    initialize_schedule 1000
    result="$(select_next_service 1000)"
    IFS='|' read -r unit wait <<< "$result"
    assert_ne '' "$unit"
    assert_eq 0 "$wait"
}

test_single_service_reselects_after_off_time() {
    local result unit wait
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s --max-off 30s
    validate_configuration
    SERVICE_LAST_STOP[alpha.service]=100
    result="$(select_next_service 120)"
    IFS='|' read -r unit wait <<< "$result"
    assert_eq alpha.service "$unit"
}

test_dependency_lifecycle_order() {
    local joined
    declare -a EVENTS=()

    reset_configuration
    octoserat_service \
        --unit alpha.service --run 60s --off 600s \
        --dependencies 'one.service two.service' \
        --dependency-startup 5s --dependency-shutdown 1s
    validate_configuration

    start_unit() { EVENTS+=("start:$1"); }
    stop_unit() { EVENTS+=("stop:$1"); }
    sleep_for() { EVENTS+=("sleep:$1"); }
    now_epoch() { printf '1234\n'; }

    run_lifecycle alpha.service
    joined="$(IFS=,; printf '%s' "${EVENTS[*]}")"
    assert_eq \
        'start:one.service,start:two.service,sleep:5,start:alpha.service,sleep:60,stop:alpha.service,sleep:1,stop:two.service,stop:one.service' \
        "$joined"
    assert_eq 1234 "${SERVICE_LAST_STOP[alpha.service]}"
}

test_lifecycle_without_dependencies() {
    local joined
    declare -a EVENTS=()

    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s
    validate_configuration
    start_unit() { EVENTS+=("start:$1"); }
    stop_unit() { EVENTS+=("stop:$1"); }
    sleep_for() { EVENTS+=("sleep:$1"); }
    now_epoch() { printf '99\n'; }

    run_lifecycle alpha.service
    joined="$(IFS=,; printf '%s' "${EVENTS[*]}")"
    assert_eq 'sleep:0,start:alpha.service,sleep:10,stop:alpha.service,sleep:0' "$joined"
}

test_dependency_failure_cleans_started_dependency() {
    local joined
    declare -a EVENTS=()

    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s --dependencies 'one.service two.service'
    validate_configuration
    start_unit() { EVENTS+=("start:$1"); [[ "$1" != two.service ]]; }
    stop_unit() { EVENTS+=("stop:$1"); }

    if run_lifecycle alpha.service; then fail "lifecycle should fail"; fi
    joined="$(IFS=,; printf '%s' "${EVENTS[*]}")"
    assert_eq 'start:one.service,start:two.service,stop:one.service' "$joined"
}

test_allowlist_rejects_unknown_before_systemctl() {
    local calls
    calls="$(mktemp)"
    trap 'rm -f "$calls"' RETURN
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s
    validate_configuration
    systemctl() { printf '%s\n' "$*" >> "$calls"; }
    if systemctl_user start unrelated.service; then fail "unknown unit should be rejected"; fi
    assert_eq '' "$(cat "$calls")"
}

test_systemctl_always_uses_user_manager() {
    local calls
    calls="$(mktemp)"
    trap 'rm -f "$calls"' RETURN
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s
    validate_configuration
    systemctl() { printf '%s\n' "$*" >> "$calls"; }
    systemctl_user start alpha.service
    systemctl_user stop alpha.service
    assert_eq $'--user start alpha.service\n--user stop alpha.service' "$(cat "$calls")"
}

test_normalization_touches_only_configured_units() {
    local calls text
    calls="$(mktemp)"
    trap 'rm -f "$calls"' RETURN
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s --dependencies helper.service
    octoserat_timed_service --unit clock.service --schedule daily --start 08:00 --end 09:00 --dependencies timer-helper.service
    validate_configuration
    systemctl() { printf '%s\n' "$*" >> "$calls"; }

    normalize_units
    text="$(cat "$calls")"
    assert_contains "$text" '--user stop alpha.service'
    assert_contains "$text" '--user stop helper.service'
    assert_contains "$text" '--user stop clock.service'
    assert_contains "$text" '--user stop timer-helper.service'
    assert_not_contains "$text" 'unrelated.service'
}

test_cleanup_order() {
    local joined
    declare -a EVENTS=()
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 20s --dependencies 'one.service two.service'
    validate_configuration
    stop_unit() { EVENTS+=("stop:$1"); }
    CURRENT_PRIMARY=alpha.service
    CURRENT_DEPENDENCIES=(one.service two.service)
    stop_current_lifecycle
    joined="$(IFS=,; printf '%s' "${EVENTS[*]}")"
    assert_eq 'stop:alpha.service,stop:two.service,stop:one.service' "$joined"
}

test_daily_recent_and_next_start() {
    local now recent next
    reset_configuration
    octoserat_timed_service --unit clock.service --schedule daily --start 10:00 --end 11:00
    now="$(date -d '2026-07-10 20:30:00' +%s)"
    recent="$(timed_recent_start clock.service "$now")"
    next="$(timed_next_start clock.service "$now")"
    assert_eq '2026-07-10 10:00:00' "$(date -d "@$recent" '+%F %T')"
    assert_eq '2026-07-11 10:00:00' "$(date -d "@$next" '+%F %T')"
}

test_weekly_window_is_active() {
    local now info unit start end dispatch
    reset_configuration
    octoserat_timed_service --unit friday.service --schedule weekly --day Friday --start 20:00 --end 22:00
    now="$(date -d '2026-07-10 20:30:00' +%s)"
    info="$(active_timed_service "$now")"
    IFS='|' read -r unit start end dispatch <<< "$info"
    assert_eq friday.service "$unit"
    assert_eq '2026-07-10 20:00:00' "$(date -d "@$start" '+%F %T')"
    assert_eq '2026-07-10 22:00:00' "$(date -d "@$end" '+%F %T')"
}

test_monthly_day_skips_missing_month() {
    local now recent next
    reset_configuration
    octoserat_timed_service --unit monthly.service --schedule monthly --day 31 --start 01:00 --end 03:00
    now="$(date -d '2026-04-01 00:00:00' +%s)"
    recent="$(timed_recent_start monthly.service "$now")"
    next="$(timed_next_start monthly.service "$now")"
    assert_eq '2026-03-31 01:00:00' "$(date -d "@$recent" '+%F %T')"
    assert_eq '2026-05-31 01:00:00' "$(date -d "@$next" '+%F %T')"
}

test_overnight_window_remains_active() {
    local now info unit start end dispatch
    reset_configuration
    octoserat_timed_service --unit night.service --schedule daily --start 22:00 --end 02:00
    now="$(date -d '2026-07-11 01:00:00' +%s)"
    info="$(active_timed_service "$now")"
    IFS='|' read -r unit start end dispatch <<< "$info"
    assert_eq night.service "$unit"
    assert_eq '2026-07-10 22:00:00' "$(date -d "@$start" '+%F %T')"
    assert_eq '2026-07-11 02:00:00' "$(date -d "@$end" '+%F %T')"
}

test_dependency_prewarm_owns_slot_before_start() {
    local now info unit start end dispatch
    reset_configuration
    octoserat_timed_service \
        --unit clock.service --schedule daily --start 10:00 --end 11:00 \
        --dependencies helper.service --dependency-startup 5m
    now="$(date -d '2026-07-10 09:57:00' +%s)"
    info="$(active_timed_service "$now")"
    IFS='|' read -r unit start end dispatch <<< "$info"
    assert_eq clock.service "$unit"
    assert_eq '2026-07-10 09:55:00' "$(date -d "@$dispatch" '+%F %T')"
}

test_next_timed_dispatch_uses_earliest_window() {
    local now dispatch
    reset_configuration
    octoserat_timed_service --unit late.service --schedule daily --start 12:00 --end 13:00
    octoserat_timed_service \
        --unit early.service --schedule daily --start 10:00 --end 11:00 \
        --dependencies helper.service --dependency-startup 5m
    now="$(date -d '2026-07-10 08:00:00' +%s)"
    dispatch="$(next_timed_dispatch_after "$now")"
    assert_eq '2026-07-10 09:55:00' "$(date -d "@$dispatch" '+%F %T')"
}

test_interval_lifecycle_is_preempted() {
    local joined status
    declare -a EVENTS=()
    declare -a TIMES=(100 100 105)

    reset_configuration
    octoserat_service \
        --unit alpha.service --run 60s --off 10s --max-off 100s \
        --dependencies helper.service --dependency-startup 5s --dependency-shutdown 9s
    validate_configuration

    start_unit() { EVENTS+=("start:$1"); }
    stop_unit() { EVENTS+=("stop:$1"); }
    sleep_for() { EVENTS+=("sleep:$1"); }
    now_epoch() {
        local value="${TIMES[0]}"
        TIMES=("${TIMES[@]:1}")
        printf '%s\n' "$value"
    }

    if run_interval_lifecycle alpha.service 120; then status=0; else status=$?; fi
    assert_eq 2 "$status"
    joined="$(IFS=,; printf '%s' "${EVENTS[*]}")"
    assert_eq 'start:helper.service,sleep:5,start:alpha.service,sleep:20,stop:alpha.service,stop:helper.service' "$joined"
    assert_not_contains "$joined" 'sleep:9'
}

test_timed_lifecycle_dependency_order() {
    local joined start end
    declare -a EVENTS=()
    declare -a TIMES=()

    reset_configuration
    octoserat_timed_service \
        --unit clock.service --schedule daily --start 10:00 --end 11:00 \
        --dependencies 'one.service two.service' \
        --dependency-startup 5s --dependency-shutdown 1s
    validate_configuration

    start="$(date -d '2026-07-10 10:00:00' +%s)"
    end="$(date -d '2026-07-10 11:00:00' +%s)"
    TIMES=("$((start - 5))" "$start")
    start_unit() { EVENTS+=("start:$1"); }
    stop_unit() { EVENTS+=("stop:$1"); }
    sleep_until_epoch() { EVENTS+=("until:$1"); }
    sleep_for() { EVENTS+=("sleep:$1"); }
    now_epoch() {
        local value="${TIMES[0]}"
        if ((${#TIMES[@]} > 1)); then TIMES=("${TIMES[@]:1}"); fi
        printf '%s\n' "$value"
    }

    run_timed_lifecycle clock.service "$start" "$end"
    joined="$(IFS=,; printf '%s' "${EVENTS[*]}")"
    assert_eq \
        "start:one.service,start:two.service,until:$start,start:clock.service,until:$end,stop:clock.service,sleep:1,stop:two.service,stop:one.service" \
        "$joined"
}

test_overlapping_fixed_windows_choose_first_declared() {
    local now info unit start end dispatch
    reset_configuration
    octoserat_timed_service --unit first.service --schedule daily --start 10:00 --end 12:00
    octoserat_timed_service --unit second.service --schedule daily --start 11:00 --end 13:00
    now="$(date -d '2026-07-10 11:30:00' +%s)"
    info="$(active_timed_service "$now" 2>/dev/null)"
    IFS='|' read -r unit start end dispatch <<< "$info"
    assert_eq first.service "$unit"
}

test_daily_follows_scheduler_timezone() {
    local now slot
    reset_configuration
    octoserat_timed_service --unit sample.service --schedule daily --start 03:00 --end 03:01
    now=$(date -u -d '2026-12-15 00:00' +%s)
    slot=$(TZ=Africa/Windhoek timed_next_start sample.service "$now")
    assert_eq '01:00' "$(date -u -d "@$slot" +%R)"
    slot=$(TZ=UTC timed_next_start sample.service "$now")
    assert_eq '03:00' "$(date -u -d "@$slot" +%R)"
}

run_test "daily time follows scheduler TZ" test_daily_follows_scheduler_timezone
run_test "earliest deadline wins" test_earliest_deadline_wins
run_test "declaration order breaks tie" test_declaration_order_breaks_deadline_tie
run_test "none eligible returns wait" test_none_eligible_returns_wait
run_test "dependency warmup dispatch" test_dependency_warmup_is_dispatched_early
run_test "startup makes entries eligible" test_initialize_schedule_makes_all_entries_eligible
run_test "single service reselects" test_single_service_reselects_after_off_time
run_test "dependency lifecycle order" test_dependency_lifecycle_order
run_test "lifecycle without dependencies" test_lifecycle_without_dependencies
run_test "dependency failure cleanup" test_dependency_failure_cleans_started_dependency
run_test "allow-list rejection" test_allowlist_rejects_unknown_before_systemctl
run_test "systemctl uses --user" test_systemctl_always_uses_user_manager
run_test "normalization is config-scoped" test_normalization_touches_only_configured_units
run_test "cleanup order" test_cleanup_order
run_test "daily recent and next start" test_daily_recent_and_next_start
run_test "weekly active window" test_weekly_window_is_active
run_test "monthly skips missing date" test_monthly_day_skips_missing_month
run_test "overnight window" test_overnight_window_remains_active
run_test "dependency prewarm owns slot" test_dependency_prewarm_owns_slot_before_start
run_test "next fixed dispatch" test_next_timed_dispatch_uses_earliest_window
run_test "interval preemption" test_interval_lifecycle_is_preempted
run_test "timed dependency lifecycle" test_timed_lifecycle_dependency_order
run_test "overlapping fixed priority" test_overlapping_fixed_windows_choose_first_declared

finish_tests
