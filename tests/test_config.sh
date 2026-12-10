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

finish_tests
