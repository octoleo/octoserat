#!/usr/bin/env bash

set -Eeuo pipefail
export TZ=UTC

readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd)"
source "${TEST_DIR}/testlib.sh"
source "${ROOT_DIR}/src/octoserat"

make_fake_systemctl() {
    local bin_dir="$1"
    mkdir -p "$bin_dir"
    cat > "${bin_dir}/systemctl" <<'EOF_FAKE'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${FAKE_SYSTEMCTL_LOG:?}"
exit 0
EOF_FAKE
    chmod +x "${bin_dir}/systemctl"
}

write_single_config() {
    local file="$1"
    cat > "$file" <<'EOF_CONFIG'
octoserat_service \
    --unit alpha.service \
    --run 1s \
    --off 0s \
    --max-off 10s
EOF_CONFIG
}

write_active_timed_config() {
    local file="$1" include_interval="${2:-0}" start_time end_time
    start_time="$(date -d '10 minutes ago' '+%H:%M')"
    end_time="$(date -d '10 minutes' '+%H:%M')"
    : > "$file"
    if [[ "$include_interval" == "1" ]]; then
        printf '%s\n' 'octoserat_service --unit interval.service --run 1m --off 1m --max-off 2m' >> "$file"
    fi
    cat >> "$file" <<EOF_CONFIG
octoserat_timed_service \\
    --unit clock.service \\
    --schedule daily \\
    --start $start_time \\
    --end $end_time
EOF_CONFIG
}

test_version_output() {
    assert_eq "OctoSerat $(cat "$ROOT_DIR/VERSION")" "$("${ROOT_DIR}/src/octoserat" --version)"
}

test_help_output() {
    local output
    output="$("${ROOT_DIR}/src/octoserat" --help)"
    assert_contains "$output" 'systemd user services'
    assert_contains "$output" '--cycles COUNT'
    assert_contains "$output" 'octoserat configure'
}

test_first_run_points_to_configure() {
    local temp_dir output
    temp_dir=$(mktemp -d)
    trap 'rm -rf "$temp_dir"' RETURN
    if output=$(HOME="$temp_dir" "$ROOT_DIR/src/octoserat" 2>&1); then
        fail "no-argument run with no schedule should fail"
    fi
    assert_contains "$output" 'octoserat configure'
    [[ ! -e "$temp_dir/.config/octoserat/octoserat.conf" ]] || fail "unexpected schedule"
}

test_check_prints_first_service() {
    local output
    output="$("${ROOT_DIR}/src/octoserat" --config "${ROOT_DIR}/config/octoserat.conf.example" --check)"
    assert_contains "$output" 'configuration is valid'
    assert_contains "$output" 'Immediate interval startup service: service-one.service'
    assert_contains "$output" 'Fixed-time services'
    assert_contains "$output" 'friday-window.service'
}

test_check_rejects_invalid_config() {
    local temp_dir config_file status
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/bad.conf"
    printf 'octoserat_service --unit alpha.service --run 0 --off 1m\n' > "$config_file"

    set +e
    "${ROOT_DIR}/src/octoserat" --config "$config_file" --check >/dev/null 2>&1
    status=$?
    set -e
    assert_status_failure "$status"
}

test_once_starts_first_declared_service() {
    local temp_dir config_file log_file first_start
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"

    cat > "$config_file" <<'EOF_CONFIG'
octoserat_service --unit first.service --run 1s --off 10s --max-off 20s
octoserat_service --unit second.service --run 1s --off 10s --max-off 20s
EOF_CONFIG

    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" \
    OCTOSERAT_RUNTIME_DIR="${temp_dir}/state" OCTOSERAT_LOCK_FILE="${temp_dir}/state/lock" \
    OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --once >/dev/null

    first_start="$(grep -- '--user start' "$log_file" | head -n 1)"
    assert_eq '--user start first.service' "$first_start"
    assert_not_contains "$(cat "$log_file")" 'sudo'
}

test_single_service_runs_for_two_cycles() {
    local temp_dir config_file log_file starts
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"
    write_single_config "$config_file"

    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" \
    OCTOSERAT_RUNTIME_DIR="${temp_dir}/state" OCTOSERAT_LOCK_FILE="${temp_dir}/state/lock" \
    OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --cycles 2 >/dev/null

    starts="$(grep -c -- '--user start alpha.service' "$log_file")"
    assert_eq 2 "$starts"
}

test_dependency_order_through_cli() {
    local temp_dir config_file log_file lifecycle
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"

    cat > "$config_file" <<'EOF_CONFIG'
octoserat_service \
    --unit alpha.service \
    --run 1s \
    --off 10s \
    --max-off 20s \
    --dependencies "one.service two.service" \
    --dependency-startup 1s \
    --dependency-shutdown 1s
EOF_CONFIG

    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" \
    OCTOSERAT_RUNTIME_DIR="${temp_dir}/state" OCTOSERAT_LOCK_FILE="${temp_dir}/state/lock" \
    OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --once >/dev/null

    lifecycle="$(grep -E -- '--user (start|stop)' "$log_file" | tail -n 6 | paste -sd ',' -)"
    assert_eq \
        '--user start one.service,--user start two.service,--user start alpha.service,--user stop alpha.service,--user stop two.service,--user stop one.service' \
        "$lifecycle"
}

test_every_systemctl_call_is_user_scoped() {
    local temp_dir config_file log_file line
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"
    write_single_config "$config_file"

    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" \
    OCTOSERAT_RUNTIME_DIR="${temp_dir}/state" OCTOSERAT_LOCK_FILE="${temp_dir}/state/lock" \
    OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --once >/dev/null

    while IFS= read -r line; do
        [[ "$line" == --user\ * ]] || fail "systemctl call was not user-scoped" "$line"
    done < "$log_file"
}

test_process_lock_rejects_second_scheduler() {
    local temp_dir config_file log_file status
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"
    write_single_config "$config_file"

    RUNTIME_DIR="${temp_dir}/state"
    LOCK_FILE="${temp_dir}/state/lock"
    acquire_lock

    set +e
    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" \
    OCTOSERAT_RUNTIME_DIR="$RUNTIME_DIR" OCTOSERAT_LOCK_FILE="$LOCK_FILE" OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --once >/dev/null 2>&1
    status=$?
    set -e
    assert_status_failure "$status"
}

test_invalid_cycle_count_is_rejected() {
    local status
    set +e
    "${ROOT_DIR}/src/octoserat" --cycles 0 >/dev/null 2>&1
    status=$?
    set -e
    assert_status_failure "$status"
}

test_active_fixed_service_preempts_first_interval() {
    local temp_dir config_file log_file starts
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"
    write_active_timed_config "$config_file" 1

    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" TZ=UTC \
    OCTOSERAT_RUNTIME_DIR="${temp_dir}/state" OCTOSERAT_LOCK_FILE="${temp_dir}/state/lock" \
    OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --once >/dev/null

    starts="$(grep -- '--user start' "$log_file")"
    assert_contains "$starts" '--user start clock.service'
    assert_not_contains "$starts" '--user start interval.service'
}

test_timed_only_configuration_runs() {
    local temp_dir config_file log_file
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' RETURN
    config_file="${temp_dir}/octoserat.conf"
    log_file="${temp_dir}/systemctl.log"
    : > "$log_file"
    make_fake_systemctl "${temp_dir}/bin"
    write_active_timed_config "$config_file" 0

    PATH="${temp_dir}/bin:${PATH}" HOME="$temp_dir" FAKE_SYSTEMCTL_LOG="$log_file" TZ=UTC \
    OCTOSERAT_RUNTIME_DIR="${temp_dir}/state" OCTOSERAT_LOCK_FILE="${temp_dir}/state/lock" \
    OCTOSERAT_NO_SLEEP=1 \
        "${ROOT_DIR}/src/octoserat" --config "$config_file" --once >/dev/null

    assert_contains "$(cat "$log_file")" '--user start clock.service'
    assert_contains "$(cat "$log_file")" '--user stop clock.service'
}

run_test "version output" test_version_output
run_test "first use points to configure" test_first_run_points_to_configure
run_test "help output" test_help_output
run_test "check output" test_check_prints_first_service
run_test "check rejects invalid config" test_check_rejects_invalid_config
run_test "once starts first declared service" test_once_starts_first_declared_service
run_test "single service repeats" test_single_service_runs_for_two_cycles
run_test "CLI dependency order" test_dependency_order_through_cli
run_test "all systemctl calls use --user" test_every_systemctl_call_is_user_scoped
run_test "process lock" test_process_lock_rejects_second_scheduler
run_test "reject invalid cycle count" test_invalid_cycle_count_is_rejected
run_test "active fixed preempts interval" test_active_fixed_service_preempts_first_interval
run_test "timed-only configuration" test_timed_only_configuration_runs

finish_tests
