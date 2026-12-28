#!/usr/bin/env bash

set -Eeuo pipefail

readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd)"
source "${TEST_DIR}/testlib.sh"
source "${ROOT_DIR}/src/octoserat"

test_parse_seconds() {
    assert_eq 30 "$(parse_duration 30)"
    assert_eq 30 "$(parse_duration 30s)"
}

test_parse_larger_units() {
    assert_eq 300 "$(parse_duration 5m)"
    assert_eq 7200 "$(parse_duration 2h)"
    assert_eq 86400 "$(parse_duration 1d)"
}

test_reject_malformed_duration() {
    if parse_duration 1m30s >/dev/null; then fail "combined durations must be rejected"; fi
    if parse_duration -1 >/dev/null; then fail "negative durations must be rejected"; fi
}

test_validate_unit_names() {
    validate_unit_name worker@one.service
    validate_unit_name octo-helper.service
    if validate_unit_name '../bad.service'; then fail "path-like unit must be rejected"; fi
    if validate_unit_name 'bad unit.service'; then fail "whitespace must be rejected"; fi
}

test_validate_time_of_day() {
    validate_time_of_day 00:00
    validate_time_of_day 23:59
    validate_time_of_day 12:30:45
    if validate_time_of_day 24:00; then fail "24:00 must be rejected"; fi
    if validate_time_of_day 9:30; then fail "non-padded hour must be rejected"; fi
}

test_normalize_weekday() {
    assert_eq 1 "$(normalize_weekday Monday)"
    assert_eq 5 "$(normalize_weekday fri)"
    assert_eq 7 "$(normalize_weekday 7)"
    if normalize_weekday someday >/dev/null; then fail "invalid weekday must be rejected"; fi
}

test_minimal_service_defaults() {
    reset_configuration
    octoserat_service --unit alpha.service --run 1m --off 10m

    assert_eq 1 "${#SERVICE_UNITS[@]}"
    assert_eq 60 "${SERVICE_RUN[alpha.service]}"
    assert_eq 600 "${SERVICE_OFF[alpha.service]}"
    assert_eq 600 "${SERVICE_MAX_OFF[alpha.service]}"
    assert_eq '' "${SERVICE_DEPENDENCIES[alpha.service]}"
    assert_eq 0 "${SERVICE_DEP_START[alpha.service]}"
    assert_eq 0 "${SERVICE_DEP_STOP[alpha.service]}"
}

test_optional_dependency_values() {
    reset_configuration
    octoserat_service \
        --unit alpha.service \
        --run 1m \
        --off 10m \
        --max-off 11m \
        --dependencies 'one.service two.service' \
        --dependency-startup 5s \
        --dependency-shutdown 1s

    assert_eq 'one.service two.service' "${SERVICE_DEPENDENCIES[alpha.service]}"
    assert_eq 5 "${SERVICE_DEP_START[alpha.service]}"
    assert_eq 1 "${SERVICE_DEP_STOP[alpha.service]}"
}

test_single_service_is_valid() {
    reset_configuration
    octoserat_service --unit alpha.service --run 1m --off 10m --max-off 11m
    validate_configuration
    assert_eq alpha.service "${SERVICE_UNITS[0]}"
}

test_timed_daily_defaults() {
    reset_configuration
    octoserat_timed_service --unit daily.service --schedule daily --start 08:00 --end 09:00
    validate_configuration

    assert_eq 1 "${#TIMED_UNITS[@]}"
    assert_eq daily "${TIMED_SCHEDULE[daily.service]}"
    assert_eq '' "${TIMED_DAY[daily.service]}"
    assert_eq 08:00 "${TIMED_START[daily.service]}"
    assert_eq 09:00 "${TIMED_END[daily.service]}"
    assert_eq 0 "${TIMED_DEP_START[daily.service]}"
}

test_timed_weekly_values() {
    reset_configuration
    octoserat_timed_service \
        --unit weekly.service \
        --schedule weekly \
        --day Friday \
        --start 22:00 \
        --end 02:00 \
        --dependencies helper.service \
        --dependency-startup 5s \
        --dependency-shutdown 1s
    validate_configuration

    assert_eq 5 "${TIMED_DAY[weekly.service]}"
    assert_eq 5 "${TIMED_DEP_START[weekly.service]}"
    assert_eq 1 "${TIMED_DEP_STOP[weekly.service]}"
}

test_timed_monthly_values() {
    reset_configuration
    octoserat_timed_service --unit monthly.service --schedule monthly --day 31 --start 01:00 --end 03:00
    validate_configuration
    assert_eq 31 "${TIMED_DAY[monthly.service]}"
}

test_timed_only_configuration_is_valid() {
    reset_configuration
    octoserat_timed_service --unit daily.service --schedule daily --start 08:00 --end 09:00
    validate_configuration
    assert_eq 0 "${#SERVICE_UNITS[@]}"
    assert_eq 1 "${#PRIMARY_UNITS[@]}"
}

test_reject_duplicate_primary() {
    reset_configuration
    octoserat_service --unit alpha.service --run 1m --off 10m
    if octoserat_service --unit alpha.service --run 1m --off 10m; then fail "duplicate primary must fail"; fi
}

test_reject_duplicate_across_service_types() {
    reset_configuration
    octoserat_service --unit alpha.service --run 1m --off 10m
    if octoserat_timed_service --unit alpha.service --schedule daily --start 08:00 --end 09:00; then
        fail "cross-type duplicate primary must fail"
    fi
}

test_reject_max_off_below_off() {
    reset_configuration
    if octoserat_service --unit alpha.service --run 1m --off 10m --max-off 9m; then fail "max-off below off must fail"; fi
}

test_reject_zero_runtime() {
    reset_configuration
    if octoserat_service --unit alpha.service --run 0 --off 10m; then fail "zero runtime must fail"; fi
}

test_reject_dependency_timing_without_dependency() {
    reset_configuration
    if octoserat_service --unit alpha.service --run 1m --off 10m --dependency-startup 5s; then
        fail "dependency timing without dependency must fail"
    fi
}

test_reject_self_dependency() {
    reset_configuration
    if octoserat_service --unit alpha.service --run 1m --off 10m --dependencies alpha.service; then
        fail "self dependency must fail"
    fi
}

test_reject_duplicate_dependency() {
    reset_configuration
    if octoserat_service --unit alpha.service --run 1m --off 10m --dependencies 'dep.service dep.service'; then
        fail "duplicate dependency must fail"
    fi
}

test_reject_primary_dependency_conflict() {
    reset_configuration
    octoserat_service --unit alpha.service --run 1m --off 10m --dependencies dep.service
    octoserat_timed_service --unit dep.service --schedule daily --start 08:00 --end 09:00
    if validate_configuration; then fail "primary/dependency conflict must fail"; fi
}

test_reject_overloaded_schedule() {
    reset_configuration
    octoserat_service --unit alpha.service --run 10s --off 1s --max-off 1s
    octoserat_service --unit beta.service --run 10s --off 1s --max-off 1s
    if validate_configuration; then fail "overloaded schedule must fail"; fi
}

test_reject_invalid_timed_schedule() {
    reset_configuration
    if octoserat_timed_service --unit bad.service --schedule yearly --start 08:00 --end 09:00; then
        fail "unsupported fixed schedule must fail"
    fi
}

test_reject_weekly_without_day() {
    reset_configuration
    if octoserat_timed_service --unit bad.service --schedule weekly --start 08:00 --end 09:00; then
        fail "weekly schedule without day must fail"
    fi
}

test_reject_daily_with_day() {
    reset_configuration
    if octoserat_timed_service --unit bad.service --schedule daily --day Friday --start 08:00 --end 09:00; then
        fail "daily schedule with day must fail"
    fi
}

test_reject_monthly_invalid_day() {
    reset_configuration
    if octoserat_timed_service --unit bad.service --schedule monthly --day 32 --start 08:00 --end 09:00; then
        fail "monthly day 32 must fail"
    fi
}

test_reject_equal_fixed_times() {
    reset_configuration
    if octoserat_timed_service --unit bad.service --schedule daily --start 08:00 --end 08:00; then
        fail "equal fixed start/end must fail"
    fi
}

test_allowlist_contains_only_declared_units() {
    reset_configuration
    octoserat_service --unit alpha.service --run 1m --off 10m --dependencies helper.service
    octoserat_timed_service --unit daily.service --schedule daily --start 08:00 --end 09:00 --dependencies timer-helper.service
    validate_configuration

    assert_eq 1 "${ALLOWED_UNITS[alpha.service]}"
    assert_eq 1 "${ALLOWED_UNITS[helper.service]}"
    assert_eq 1 "${ALLOWED_UNITS[daily.service]}"
    assert_eq 1 "${ALLOWED_UNITS[timer-helper.service]}"
    [[ -z "${ALLOWED_UNITS[unrelated.service]+x}" ]] || fail "unrelated unit was allow-listed"
}

test_config_registration_error_is_not_hidden() {
    local file
    file="$(mktemp)"
    trap 'rm -f "$file"' RETURN
    cat > "$file" <<'EOF_CONFIG'
octoserat_service --unit bad.service --run 0 --off 1m
octoserat_service --unit good.service --run 1m --off 10m
EOF_CONFIG
    if load_configuration "$file"; then fail "invalid declaration must fail whole config"; fi
}

test_example_config_is_valid() {
    load_configuration "${ROOT_DIR}/config/octoserat.conf.example"
    assert_eq 2 "${#SERVICE_UNITS[@]}"
    assert_eq 3 "${#TIMED_UNITS[@]}"
    assert_eq service-one.service "${SERVICE_UNITS[0]}"
}

test_implicit_stage_for_legacy_entries() {
    reset_configuration
    octoserat_service --unit a.service --run 1 --off 2
    octoserat_timed_service --unit b.service --schedule daily --start 08:00 --end 09:00
    octoserat_timed_service --unit c.service --schedule daily --trigger 10:00
    octoserat_disabled octoserat_service --unit d.service --run 3 --off 5
    validate_configuration
    assert_eq A "${STAGE_IDS[*]}"
    local unit
    for unit in a.service b.service c.service d.service; do
        assert_eq A "${UNIT_STAGE[$unit]}"
        assert_eq '' "${UNIT_SYNC[$unit]}"
    done
    assert_eq a.service "${GROUP_MEMBERS[a.service]}"
    assert_eq '' "${SYNC_GROUP[d.service]-}"
}

test_stage_registry() {
    reset_configuration
    assert_eq B "$(next_stage_id)"
    octoserat_service --unit b.service --stage Z --run 5 --off 5
    octoserat_stage --name 'User "display" & reports' --id Z
    assert_eq 'A Z' "${STAGE_IDS[*]}"
    assert_eq AA "$(next_stage_id)"
    octoserat_stage --id AZ
    assert_eq BA "$(next_stage_id)"
    octoserat_stage --id ZZ
    octoserat_stage --id Y
    assert_eq AAA "$(next_stage_id)"
    validate_configuration
    assert_contains "$(print_schedule)" 'Stage Z (User "display" & reports)'
    if octoserat_stage --id Z; then fail "duplicate stage declaration"; fi
    if octoserat_stage --id A --name $'line\nbreak'; then fail "multiline name"; fi
    if octoserat_stage --id 1; then fail "numeric stage ID"; fi
    if octoserat_service --unit bad.service --stage ab --run 5 --off 5; then fail "lowercase stage"; fi
    if octoserat_timed_service --unit bad.service --stage 'A B' --schedule daily --trigger 08:00; then
        fail "invalid timed stage"
    fi
    reset_configuration
    assert_eq A "${STAGE_IDS[*]}"
    assert_eq '' "${STAGE_NAME[A]}"
    octoserat_stage --id A --name 'Empty stage'
    validate_configuration
    assert_contains "$(print_schedule)" 'No enabled services on this stage.'
}

test_capacity_is_per_stage() {
    reset_configuration
    octoserat_service --unit a.service --run 9 --off 1
    octoserat_service --unit b.service --run 9 --off 1 --stage B
    validate_configuration
    assert_eq 900000 "${STAGE_UTILIZATION[A]}"
    assert_eq 900000 "${STAGE_UTILIZATION[B]}"
    octoserat_service --unit c.service --run 2 --off 8 --stage B
    if validate_configuration; then fail "overloaded stage B"; fi
}

test_transitive_sync_group() {
    reset_configuration
    # Links may point forward, backward or in both directions. Group members
    # retain declaration order, and unequal runs have a common 20s period.
    octoserat_service --unit a.service --run 4 --off 14 --max-off 20 --sync-with d.service
    octoserat_service --unit b.service --stage B --run 8 --off 12 --sync-with c.service
    octoserat_service --unit c.service --stage C --run 5 --off 15 --sync-with d.service \
        --dependencies helper.service --dependency-startup 2
    octoserat_service --unit d.service --stage D --run 8 --off 12 --sync-with c.service
    validate_configuration
    assert_eq a.service "${SYNC_GROUP[b.service]}"
    assert_eq 'a.service b.service c.service d.service' "${GROUP_MEMBERS[a.service]}"
    assert_eq 20 "${GROUP_PERIOD[a.service]}"
    assert_eq 2 "${GROUP_WARMUP[a.service]}"
    assert_eq 300000 "${STAGE_UTILIZATION[A]}"
    assert_eq 500000 "${STAGE_UTILIZATION[B]}"
}

test_sync_rejects_infeasible_intervals() {
    reset_configuration
    octoserat_service --unit a.service --run 5 --off 5 --sync-with b.service
    octoserat_service --unit b.service --stage B --run 5 --off 6
    if validate_configuration; then fail "disjoint repeat periods"; fi
    reset_configuration
    octoserat_service --unit a.service --run 9 --off 1 --max-off 10 --sync-with b.service
    octoserat_service --unit b.service --stage B --run 5 --off 5 \
        --dependencies helper.service --dependency-startup 2
    if validate_configuration; then fail "group warm-up exceeds the tightest period"; fi
}

test_sync_rejects_bad_links() {
    reset_configuration
    if octoserat_service --unit a.service --run 1 --off 2 --sync-with a.service; then fail "self link"; fi
    if octoserat_service --unit a.service --run 1 --off 2 --sync-with ''; then fail "empty link"; fi
    octoserat_service --unit a.service --run 1 --off 2 --sync-with b.service
    if validate_configuration; then fail "missing peer"; fi
    octoserat_service --unit b.service --stage B --run 1 --off 2
    octoserat_service --unit c.service --run 1 --off 2 --sync-with b.service
    if validate_configuration; then fail "transitive same-stage conflict"; fi
    reset_configuration
    octoserat_service --unit a.service --run 1 --off 2
    octoserat_timed_service --unit b.service --stage B --schedule daily --trigger 10:00 --sync-with a.service
    if validate_configuration; then fail "mixed interval and calendar clocks"; fi
}

test_sync_timed_entries() {
    reset_configuration
    octoserat_timed_service --unit a.service --schedule weekly --day Friday --start 08:00:00 --end 09:00
    octoserat_timed_service --unit b.service --stage B --schedule weekly --day 5 --trigger 08:00 \
        --sync-with a.service --dependencies helper.service --dependency-startup 30s
    validate_configuration
    assert_eq 'a.service b.service' "${GROUP_MEMBERS[a.service]}"
    assert_eq 30 "${GROUP_WARMUP[a.service]}"
    assert_contains "$(print_schedule)" 'Synchronized start: a.service b.service'
    octoserat_timed_service --unit c.service --stage C --schedule weekly --day Friday --trigger 08:00:01 --sync-with b.service
    if validate_configuration; then fail "different timed starts"; fi
    reset_configuration
    octoserat_timed_service --unit a.service --schedule weekly --day Friday --trigger 08:00
    octoserat_timed_service --unit b.service --stage B --schedule weekly --day Saturday --trigger 08:00 --sync-with a.service
    if validate_configuration; then fail "different timed recurrence"; fi
}

test_disabled_sync_links() {
    reset_configuration
    octoserat_service --unit a.service --run 1 --off 2 --sync-with b.service
    octoserat_disabled octoserat_service --unit b.service --stage B --run 1 --off 2 --sync-with c.service
    octoserat_service --unit c.service --stage C --run 1 --off 2
    validate_configuration
    assert_eq B "${UNIT_STAGE[b.service]}"
    assert_eq a.service "${GROUP_MEMBERS[a.service]}"
    assert_eq c.service "${GROUP_MEMBERS[c.service]}"
    assert_eq '' "${ALLOWED_UNITS[b.service]-}"
    local output
    output=$(print_schedule)
    assert_contains "$output" 'Paused synchronization (disabled service): a.service and b.service'
    assert_contains "$output" 'Paused synchronization (disabled service): b.service and c.service'
}

run_test "parse seconds" test_parse_seconds
run_test "parse minute/hour/day" test_parse_larger_units
run_test "reject malformed duration" test_reject_malformed_duration
run_test "validate unit names" test_validate_unit_names
run_test "validate time of day" test_validate_time_of_day
run_test "normalize weekday" test_normalize_weekday
run_test "minimal service defaults" test_minimal_service_defaults
run_test "optional dependency values" test_optional_dependency_values
run_test "single service config" test_single_service_is_valid
run_test "timed daily defaults" test_timed_daily_defaults
run_test "timed weekly values" test_timed_weekly_values
run_test "timed monthly values" test_timed_monthly_values
run_test "timed-only config" test_timed_only_configuration_is_valid
run_test "reject duplicate primary" test_reject_duplicate_primary
run_test "reject duplicate across types" test_reject_duplicate_across_service_types
run_test "reject max-off below off" test_reject_max_off_below_off
run_test "reject zero runtime" test_reject_zero_runtime
run_test "reject dependency timing without dependency" test_reject_dependency_timing_without_dependency
run_test "reject self dependency" test_reject_self_dependency
run_test "reject duplicate dependency" test_reject_duplicate_dependency
run_test "reject primary/dependency conflict" test_reject_primary_dependency_conflict
run_test "reject overloaded schedule" test_reject_overloaded_schedule
run_test "reject invalid fixed schedule" test_reject_invalid_timed_schedule
run_test "reject weekly without day" test_reject_weekly_without_day
run_test "reject daily with day" test_reject_daily_with_day
run_test "reject monthly invalid day" test_reject_monthly_invalid_day
run_test "reject equal fixed times" test_reject_equal_fixed_times
run_test "allow-list declared units" test_allowlist_contains_only_declared_units
run_test "config errors are retained" test_config_registration_error_is_not_hidden
run_test "example config validates" test_example_config_is_valid
run_test "all legacy modes and disabled entries default to A" test_implicit_stage_for_legacy_entries
run_test "stage registration, names and ID carry" test_stage_registry
run_test "each stage has independent capacity" test_capacity_is_per_stage
run_test "forward, chained and reciprocal links preserve declaration order" test_transitive_sync_group
run_test "reject impossible synchronized intervals" test_sync_rejects_infeasible_intervals
run_test "reject invalid synchronization links" test_sync_rejects_bad_links
run_test "validate synchronized windows and triggers" test_sync_timed_entries
run_test "disabling a primary pauses incoming and outgoing links" test_disabled_sync_links

finish_tests
