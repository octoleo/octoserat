#!/usr/bin/env bash

set -Eeuo pipefail

readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd)"
source "${TEST_DIR}/testlib.sh"

make_fake_systemctl() {
    local bin_dir="$1"
    mkdir -p "$bin_dir"
    cat > "${bin_dir}/systemctl" <<'EOF_FAKE'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${FAKE_SYSTEMCTL_LOG:?}"

if [[ "$*" == "--user is-active --quiet octoserat.service" ]]; then
    [[ "${FAKE_SYSTEMCTL_ACTIVE:-0}" == "1" ]] && exit 0
    exit 3
fi

exit 0
EOF_FAKE
    chmod +x "${bin_dir}/systemctl"
}

run_manager() {
    local home_dir="$1" input="$2"
    shift 2

    mkdir -p "$home_dir"
    make_fake_systemctl "${home_dir}/fake-bin"
    : > "${home_dir}/systemctl.log"

    printf '%s' "$input" | \
        PATH="${home_dir}/fake-bin:${PATH}" \
        HOME="$home_dir" \
        FAKE_SYSTEMCTL_LOG="${home_dir}/systemctl.log" \
        FAKE_SYSTEMCTL_ACTIVE="${FAKE_SYSTEMCTL_ACTIVE:-0}" \
        OCTOSERAT_MANAGER_TEST_MODE=1 \
        "${ROOT_DIR}/octoserat.sh" "$@"
}

write_valid_config() {
    local file="$1"
    cat > "$file" <<'EOF_CONFIG'
octoserat_service \
    --unit supplied.service \
    --run 1m \
    --off 10m \
    --max-off 11m
EOF_CONFIG
}

write_valid_timed_config() {
    local file="$1"
    cat > "$file" <<'EOF_CONFIG'
octoserat_timed_service \
    --unit weekly.service \
    --schedule weekly \
    --day Friday \
    --start 22:00 \
    --end 02:00 \
    --dependencies helper.service \
    --dependency-startup 5s \
    --dependency-shutdown 1s
EOF_CONFIG
}

test_interactive_install_without_dependencies() {
    local home_dir config content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'1\nalpha.service\n1m\n10m\n11m\n\nn\n' >/dev/null

    config="${home_dir}/.config/octoserat/octoserat.conf"
    assert_file_exists "$config"
    assert_executable "${home_dir}/.local/bin/octoserat"
    assert_file_exists "${home_dir}/.config/systemd/user/octoserat.service"
    assert_eq 600 "$(stat -c '%a' "$config")"
    assert_eq 700 "$(stat -c '%a' "${home_dir}/.config/octoserat")"
    assert_eq 700 "$(stat -c '%a' "${home_dir}/.local/state/octoserat")"

    content="$(cat "$config")"
    assert_contains "$content" '--unit alpha.service'
    assert_not_contains "$content" '--dependencies'
    assert_not_contains "$content" '--dependency-startup'
    assert_not_contains "$content" '--dependency-shutdown'
}

test_interactive_install_with_dependencies() {
    local home_dir config content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'1\nalpha.service\n1m\n10m\n11m\none.service, two.service\n5s\n1s\nn\n' >/dev/null

    config="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$config")"
    assert_contains "$content" '--dependencies one.service\ two.service'
    assert_contains "$content" '--dependency-startup 5s'
    assert_contains "$content" '--dependency-shutdown 1s'
    HOME="$home_dir" "${home_dir}/.local/bin/octoserat" --config "$config" --check >/dev/null
}

test_interactive_loop_adds_multiple_services() {
    local home_dir config content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'1\nfirst.service\n1m\n10m\n11m\n\ny\n1\nsecond.service\n5m\n5m\n6m\n\nn\n' >/dev/null

    config="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$config")"
    assert_contains "$content" '--unit first.service'
    assert_contains "$content" '--unit second.service'
    assert_eq 2 "$(grep -c '^octoserat_service' "$config")"
}

test_interactive_daily_fixed_service() {
    local home_dir config content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'2\ndaily.service\n1\n08:00\n09:00\n\nn\n' >/dev/null
    config="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$config")"
    assert_contains "$content" 'octoserat_timed_service'
    assert_contains "$content" '--schedule daily'
    assert_contains "$content" '--start 08:00'
    assert_contains "$content" '--end 09:00'
    assert_not_contains "$content" '--day'
}

test_interactive_weekly_fixed_service() {
    local home_dir config content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'2\nweekly.service\n2\nFriday\n22:00\n02:00\nhelper.service\n5s\n1s\nn\n' >/dev/null
    config="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$config")"
    assert_contains "$content" '--schedule weekly'
    assert_contains "$content" '--day Friday'
    assert_contains "$content" '--dependencies helper.service'
}

test_interactive_monthly_fixed_service() {
    local home_dir config content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'2\nmonthly.service\n3\n31\n01:00\n03:00\n\nn\n' >/dev/null
    config="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$config")"
    assert_contains "$content" '--schedule monthly'
    assert_contains "$content" '--day 31'
}

test_existing_config_can_append_service() {
    local home_dir supplied installed content backup_count
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null

    run_manager "$home_dir" $'n\ny\n2\nadded.service\n1\n12:00\n13:00\n\nn\n' >/dev/null
    installed="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$installed")"
    assert_contains "$content" 'supplied.service'
    assert_contains "$content" 'added.service'
    backup_count="$(find "${home_dir}/.config/octoserat" -maxdepth 1 -name 'octoserat.conf.*.bak' | wc -l)"
    assert_eq 1 "$backup_count"
}

test_existing_config_can_be_preserved_interactively() {
    local home_dir supplied installed before after
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    installed="${home_dir}/.config/octoserat/octoserat.conf"
    before="$(cat "$installed")"

    run_manager "$home_dir" $'n\nn\n' >/dev/null
    after="$(cat "$installed")"
    assert_eq "$before" "$after"
}

test_existing_interval_values_are_edit_defaults() {
    local home_dir supplied installed content backup_count
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null

    # Change existing services: yes. Every blank field keeps its displayed
    # default. Add more services: no.
    run_manager "$home_dir" $'y\n\n\n\n\n\n\nn\n' >/dev/null

    installed="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$installed")"
    assert_contains "$content" '--unit supplied.service'
    assert_contains "$content" '--run 1m'
    assert_contains "$content" '--off 10m'
    assert_contains "$content" '--max-off 11m'
    assert_eq 1 "$(grep -c '^octoserat_service' "$installed")"
    backup_count="$(find "${home_dir}/.config/octoserat" -maxdepth 1 -name 'octoserat.conf.*.bak' | wc -l)"
    assert_eq 1 "$backup_count"
}

test_existing_timed_values_are_edit_defaults() {
    local home_dir supplied installed content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_timed_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null

    # Keep type, unit, recurrence, day, times, dependencies, and dependency
    # delays by accepting every displayed default; then decline adding more.
    run_manager "$home_dir" $'y\n\n\n\n\n\n\n\n\n\nn\n' >/dev/null

    installed="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$installed")"
    assert_contains "$content" '--unit weekly.service'
    assert_contains "$content" '--schedule weekly'
    assert_contains "$content" '--day Friday'
    assert_contains "$content" '--start 22:00'
    assert_contains "$content" '--end 02:00'
    assert_contains "$content" '--dependencies helper.service'
    assert_contains "$content" '--dependency-startup 5s'
    assert_contains "$content" '--dependency-shutdown 1s'
}

test_existing_service_can_be_changed_then_more_added() {
    local home_dir supplied installed content
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null

    run_manager "$home_dir" $'y\n\n\n2m\n8m\n9m\n\ny\n2\nadded.service\n1\n12:00\n13:00\n\nn\n' >/dev/null

    installed="${home_dir}/.config/octoserat/octoserat.conf"
    content="$(cat "$installed")"
    assert_contains "$content" '--unit supplied.service'
    assert_contains "$content" '--run 2m'
    assert_contains "$content" '--off 8m'
    assert_contains "$content" '--max-off 9m'
    assert_contains "$content" '--unit added.service'
    assert_contains "$content" '--schedule daily'
    assert_eq 1 "$(grep -c '^octoserat_service' "$installed")"
    assert_eq 1 "$(grep -c '^octoserat_timed_service' "$installed")"
}

test_reconfigure_can_preserve_existing_and_add_nothing() {
    local home_dir supplied installed before after backup_count
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    installed="${home_dir}/.config/octoserat/octoserat.conf"
    before="$(cat "$installed")"

    run_manager "$home_dir" $'n\nn\n' --reconfigure >/dev/null
    after="$(cat "$installed")"
    assert_eq "$before" "$after"
    backup_count="$(find "${home_dir}/.config/octoserat" -maxdepth 1 -name 'octoserat.conf.*.bak' | wc -l)"
    assert_eq 0 "$backup_count"
}

test_manager_never_starts_or_enables_octoserat() {
    local home_dir calls
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    run_manager "$home_dir" $'1\nalpha.service\n1m\n10m\n11m\n\nn\n' >/dev/null
    calls="$(cat "${home_dir}/systemctl.log")"
    assert_contains "$calls" '--user is-active --quiet octoserat.service'
    assert_contains "$calls" '--user daemon-reload'
    assert_not_contains "$calls" '--user restart octoserat.service'
    assert_not_contains "$calls" '--user enable'
}

test_supplied_config_install() {
    local home_dir supplied installed
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    installed="${home_dir}/.config/octoserat/octoserat.conf"
    assert_file_exists "$installed"
    assert_contains "$(cat "$installed")" 'supplied.service'
}

test_noninteractive_reinstall_preserves_existing_config() {
    local home_dir supplied installed before after
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    installed="${home_dir}/.config/octoserat/octoserat.conf"
    printf '\n# retained marker\n' >> "$installed"
    before="$(cat "$installed")"

    run_manager "$home_dir" '' --non-interactive >/dev/null
    after="$(cat "$installed")"
    assert_eq "$before" "$after"
}

test_reconfigure_creates_backup() {
    local home_dir supplied backup_count
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    run_manager "$home_dir" $'\n\nnew.service\n2m\n8m\n9m\n\nn\n' --reconfigure >/dev/null

    backup_count="$(find "${home_dir}/.config/octoserat" -maxdepth 1 -name 'octoserat.conf.*.bak' | wc -l)"
    assert_eq 1 "$backup_count"
    assert_contains "$(cat "${home_dir}/.config/octoserat/octoserat.conf")" 'new.service'
}

test_invalid_supplied_config_is_rejected() {
    local home_dir supplied status
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/invalid.conf"
    printf 'octoserat_service --unit bad.service --run 0 --off 1m\n' > "$supplied"
    make_fake_systemctl "${home_dir}/fake-bin"
    : > "${home_dir}/systemctl.log"

    set +e
    PATH="${home_dir}/fake-bin:${PATH}" HOME="$home_dir" FAKE_SYSTEMCTL_LOG="${home_dir}/systemctl.log" \
    OCTOSERAT_MANAGER_TEST_MODE=1 \
        "${ROOT_DIR}/octoserat.sh" --config "$supplied" >/dev/null 2>&1
    status=$?
    set -e
    assert_status_failure "$status"
    [[ ! -e "${home_dir}/.local/bin/octoserat" ]] || fail "invalid config should not install command"
}

test_noninteractive_without_config_fails() {
    local home_dir status
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    make_fake_systemctl "${home_dir}/fake-bin"
    : > "${home_dir}/systemctl.log"

    set +e
    PATH="${home_dir}/fake-bin:${PATH}" HOME="$home_dir" FAKE_SYSTEMCTL_LOG="${home_dir}/systemctl.log" \
    OCTOSERAT_MANAGER_TEST_MODE=1 \
        "${ROOT_DIR}/octoserat.sh" --non-interactive >/dev/null 2>&1
    status=$?
    set -e
    assert_status_failure "$status"
}

test_user_unit_uses_home_specifier_and_user_target() {
    local content
    content="$(cat "${ROOT_DIR}/systemd/octoserat.service")"
    assert_contains "$content" 'ExecStart=%h/.local/bin/octoserat'
    assert_contains "$content" '--config %h/.config/octoserat/octoserat.conf'
    assert_contains "$content" 'WantedBy=default.target'
    assert_not_contains "$content" 'multi-user.target'
    assert_not_contains "$content" 'User='
    assert_not_contains "$content" '/etc/octoserat'
}

test_root_execution_is_rejected_outside_test_mode() {
    local home_dir status output
    ((EUID == 0)) || return 0
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    set +e
    output="$(HOME="$home_dir" "${ROOT_DIR}/octoserat.sh" --non-interactive 2>&1)"
    status=$?
    set -e
    assert_status_failure "$status"
    assert_contains "$output" 'do not run this manager as root'
}

test_runtime_is_refreshed_and_hash_verified() {
    local home_dir supplied installed manifest source_hash installed_hash
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    installed="${home_dir}/.local/bin/octoserat"
    manifest="${home_dir}/.local/share/doc/octoserat/SHA256SUMS.installed"

    printf '\n# deliberately stale installed runtime\n' >> "$installed"
    run_manager "$home_dir" '' --non-interactive >/dev/null

    cmp -s "${ROOT_DIR}/src/octoserat" "$installed" || \
        fail "installed runtime should exactly match the repository runtime"

    source_hash="$(sha256sum "${ROOT_DIR}/src/octoserat" | awk '{print $1}')"
    installed_hash="$(sha256sum "$installed" | awk '{print $1}')"
    assert_eq "$source_hash" "$installed_hash"
    assert_file_exists "$manifest"
    assert_contains "$(cat "$manifest")" "${source_hash}  .local/bin/octoserat"
}

test_active_service_restarts_after_runtime_update() {
    local home_dir supplied calls
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    printf '\n# stale runtime\n' >> "${home_dir}/.local/bin/octoserat"

    FAKE_SYSTEMCTL_ACTIVE=1 run_manager "$home_dir" '' --non-interactive >/dev/null
    calls="$(cat "${home_dir}/systemctl.log")"
    assert_contains "$calls" '--user is-active --quiet octoserat.service'
    assert_contains "$calls" '--user restart octoserat.service'
}

test_active_service_is_not_restarted_when_files_are_current() {
    local home_dir supplied calls
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    FAKE_SYSTEMCTL_ACTIVE=1 run_manager "$home_dir" '' --non-interactive >/dev/null
    calls="$(cat "${home_dir}/systemctl.log")"

    assert_contains "$calls" '--user is-active --quiet octoserat.service'
    assert_not_contains "$calls" '--user restart octoserat.service'
}

test_complete_uninstall_removes_octoserat_files() {
    local home_dir supplied calls
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    printf 'backup\n' > "${home_dir}/.config/octoserat/octoserat.conf.manual.bak"
    printf 'state\n' > "${home_dir}/.local/state/octoserat/test.state"
    mkdir -p "${home_dir}/.config/systemd/user/default.target.wants"
    ln -s ../octoserat.service \
        "${home_dir}/.config/systemd/user/default.target.wants/octoserat.service"

    run_manager "$home_dir" '' --uninstall --yes >/dev/null
    calls="$(cat "${home_dir}/systemctl.log")"

    [[ ! -e "${home_dir}/.local/bin/octoserat" ]] || fail "runtime should be removed"
    [[ ! -e "${home_dir}/.config/systemd/user/octoserat.service" ]] || fail "unit should be removed"
    [[ ! -e "${home_dir}/.config/octoserat" ]] || fail "configuration directory should be removed"
    [[ ! -e "${home_dir}/.local/state/octoserat" ]] || fail "state directory should be removed"
    [[ ! -e "${home_dir}/.local/share/doc/octoserat" ]] || fail "documentation should be removed"
    [[ ! -e "${home_dir}/.config/systemd/user/default.target.wants/octoserat.service" ]] || \
        fail "enablement symlink should be removed"

    assert_contains "$calls" '--user disable --now octoserat.service'
    assert_contains "$calls" '--user reset-failed octoserat.service'
    assert_contains "$calls" '--user daemon-reload'
}

test_cancelled_uninstall_preserves_installation() {
    local home_dir supplied
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="${home_dir}/supplied.conf"
    write_valid_config "$supplied"

    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    run_manager "$home_dir" $'n\n' --uninstall >/dev/null

    assert_executable "${home_dir}/.local/bin/octoserat"
    assert_file_exists "${home_dir}/.config/octoserat/octoserat.conf"
    assert_file_exists "${home_dir}/.config/systemd/user/octoserat.service"
}

test_manager_help_and_version() {
    local help version
    help="$("${ROOT_DIR}/octoserat.sh" --help)"
    version="$("${ROOT_DIR}/octoserat.sh" --version)"

    assert_contains "$help" 'Usage: ./octoserat.sh'
    assert_contains "$help" '--uninstall'
    assert_contains "$help" 'atomically refreshes'
    assert_eq 'OctoSerat manager 2.2.0' "$version"
}

test_repository_uses_manager_and_source_layout() {
    assert_executable "${ROOT_DIR}/octoserat.sh"
    assert_executable "${ROOT_DIR}/src/octoserat"
    assert_file_exists "${ROOT_DIR}/systemd/octoserat.service"
    assert_file_exists "${ROOT_DIR}/config/octoserat.conf.example"
    [[ ! -e "${ROOT_DIR}/install.sh" ]] || fail "legacy install.sh should not remain"
    [[ ! -e "${ROOT_DIR}/octoserat" ]] || fail "runtime source should live under src"
}

run_test "interactive install without dependencies" test_interactive_install_without_dependencies
run_test "interactive install with dependencies" test_interactive_install_with_dependencies
run_test "interactive loop adds services" test_interactive_loop_adds_multiple_services
run_test "interactive daily fixed" test_interactive_daily_fixed_service
run_test "interactive weekly fixed" test_interactive_weekly_fixed_service
run_test "interactive monthly fixed" test_interactive_monthly_fixed_service
run_test "existing config appends service" test_existing_config_can_append_service
run_test "existing config preserved interactively" test_existing_config_can_be_preserved_interactively
run_test "existing interval defaults preserved during edit" test_existing_interval_values_are_edit_defaults
run_test "existing timed defaults preserved during edit" test_existing_timed_values_are_edit_defaults
run_test "edit existing then add more" test_existing_service_can_be_changed_then_more_added
run_test "reconfigure can preserve all" test_reconfigure_can_preserve_existing_and_add_nothing
run_test "manager does not start or enable" test_manager_never_starts_or_enables_octoserat
run_test "supplied config install" test_supplied_config_install
run_test "noninteractive reinstall preserves config" test_noninteractive_reinstall_preserves_existing_config
run_test "reconfigure creates backup" test_reconfigure_creates_backup
run_test "invalid supplied config rejected" test_invalid_supplied_config_is_rejected
run_test "noninteractive without config fails" test_noninteractive_without_config_fails
run_test "user unit paths and target" test_user_unit_uses_home_specifier_and_user_target
run_test "root install rejected" test_root_execution_is_rejected_outside_test_mode

run_test "runtime is refreshed and hash verified" test_runtime_is_refreshed_and_hash_verified
run_test "active service restarts after runtime update" test_active_service_restarts_after_runtime_update
run_test "current active service is not restarted" test_active_service_is_not_restarted_when_files_are_current
run_test "complete uninstall removes files" test_complete_uninstall_removes_octoserat_files
run_test "cancelled uninstall preserves files" test_cancelled_uninstall_preserves_installation
run_test "manager help and version" test_manager_help_and_version
run_test "manager and source repository layout" test_repository_uses_manager_and_source_layout

finish_tests
