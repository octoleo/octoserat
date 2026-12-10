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
if [[ "$*" == "--user try-restart octoserat.service" && "${FAKE_RESTART_FAIL:-0}" == 1 ]]; then exit 1; fi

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
        "${ROOT_DIR}/src/octoserat" configure "$@"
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
    [[ ! -e "$home_dir/.local/bin/octoserat" ]] || fail "unexpected per-user runtime"
    [[ ! -e "$home_dir/.config/systemd/user/octoserat.service" ]] || fail "unexpected per-user unit"
    assert_eq 600 "$(stat -c '%a' "$config")"
    assert_eq 700 "$(stat -c '%a' "${home_dir}/.config/octoserat")"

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
    HOME="$home_dir" "${ROOT_DIR}/src/octoserat" --config "$config" --check >/dev/null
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
    assert_not_contains "$calls" '--user daemon-reload'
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
        "${ROOT_DIR}/src/octoserat" configure --config "$supplied" >/dev/null 2>&1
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
        "${ROOT_DIR}/src/octoserat" configure --non-interactive >/dev/null 2>&1
    status=$?
    set -e
    assert_status_failure "$status"
}

test_user_unit_uses_home_specifier_and_user_target() {
    local content
    content="$(cat "${ROOT_DIR}/systemd/octoserat.service")"
    assert_contains "$content" 'ExecStart=/usr/bin/octoserat'
    assert_contains "$content" '--config %h/.config/octoserat/octoserat.conf'
    assert_contains "$content" 'WantedBy=default.target'
    assert_not_contains "$content" 'multi-user.target'
    assert_not_contains "$content" 'User='
    assert_not_contains "$content" '/etc/octoserat'
}

test_sudo_execution_is_rejected() {
    local home_dir status output
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN

    set +e
    output="$(HOME="$home_dir" SUDO_USER=another-user "${ROOT_DIR}/src/octoserat" configure --non-interactive 2>&1)"
    status=$?
    set -e
    assert_status_failure "$status"
    assert_contains "$output" 'do not run this manager as root'
}

test_eof_cancels_wizard_without_writing_config() {
    local home_dir output status=0
    home_dir=$(mktemp -d)
    trap 'rm -rf "$home_dir"' RETURN
    output=$(printf '1\n' | HOME="$home_dir" timeout 3 "$ROOT_DIR/src/octoserat" configure 2>&1) || status=$?
    assert_eq 1 "$status"
    assert_contains "$output" 'input ended'
    [[ ! -e "$home_dir/.config/octoserat/octoserat.conf" ]] || fail "partial schedule saved"
}

test_active_service_reloads_only_changed_configuration() {
    local home_dir supplied
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="$home_dir/schedule"
    write_valid_config "$supplied"
    FAKE_SYSTEMCTL_ACTIVE=1 run_manager "$home_dir" '' --config "$supplied" >/dev/null
    assert_contains "$(cat "$home_dir/systemctl.log")" '--user try-restart octoserat.service'
    FAKE_SYSTEMCTL_ACTIVE=1 run_manager "$home_dir" '' --non-interactive >/dev/null
    assert_not_contains "$(cat "$home_dir/systemctl.log")" 'restart'
}

test_unchanged_and_invalid_import_preserve_existing_schedule() {
    local home_dir supplied
    home_dir="$(mktemp -d)"
    trap 'rm -rf "$home_dir"' RETURN
    supplied="$home_dir/schedule"
    write_valid_config "$supplied"
    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    run_manager "$home_dir" '' --config "$supplied" >/dev/null
    printf '%s\n' 'octoserat_service --unit t.service --run 0s --off 1s' > "$home_dir/bad"
    if run_manager "$home_dir" '' --config "$home_dir/bad" >/dev/null 2>&1; then
        fail "invalid import succeeded"
    fi
    cmp "$supplied" "$home_dir/.config/octoserat/octoserat.conf"
    assert_eq 0 "$(find "$home_dir/.config/octoserat" -type f -name '*.bak' | wc -l)"
}

migration_fixture() {
    local home_dir=$1 prefix=$2
    mkdir -p "$prefix"/{bin,lib/octoserat,lib/systemd/user,share/octoserat}
    cp "$ROOT_DIR/src/octoserat" "$prefix/bin/"
    cp "$ROOT_DIR/lib/octoserat/configure" "$prefix/lib/octoserat/"
    cp "$ROOT_DIR/VERSION" "$prefix/share/octoserat/"
    cp "$ROOT_DIR/systemd/octoserat.service" "$prefix/lib/systemd/user/"
    mkdir -p "$home_dir"/{.local/bin,.config/systemd/user/default.target.wants,.local/share/doc/octoserat,.config/octoserat}
    printf 'legacy binary\n' > "$home_dir/.local/bin/octoserat"
    printf 'legacy unit\n' > "$home_dir/.config/systemd/user/octoserat.service"
    ln -s ../octoserat.service "$home_dir/.config/systemd/user/default.target.wants/octoserat.service"
    ( cd "$home_dir" && sha256sum .local/bin/octoserat .config/systemd/user/octoserat.service > .local/share/doc/octoserat/SHA256SUMS.installed )
    write_valid_config "$home_dir/.config/octoserat/octoserat.conf"
    make_fake_systemctl "$home_dir/fake-bin"
}

run_migrate() {
    local home_dir=$1 prefix=$2
    HOME="$home_dir" PATH="$home_dir/fake-bin:$PATH" FAKE_SYSTEMCTL_LOG="$home_dir/systemctl.log" \
        "$prefix/bin/octoserat" migrate
}

test_legacy_migration_preserves_enabled_state_and_config() {
    local tmp home_dir prefix
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' RETURN
    home_dir="$tmp/home" prefix="$tmp/usr"
    migration_fixture "$home_dir" "$prefix"
    cp "$home_dir/.config/octoserat/octoserat.conf" "$tmp/original.conf"
    FAKE_SYSTEMCTL_ACTIVE=1 run_migrate "$home_dir" "$prefix" >/dev/null
    cmp "$tmp/original.conf" "$home_dir/.config/octoserat/octoserat.conf"
    [[ ! -e "$home_dir/.local/bin/octoserat" && ! -e "$home_dir/.config/systemd/user/octoserat.service" ]] || fail "legacy files still shadow package"
    assert_eq "$prefix/lib/systemd/user/octoserat.service" "$(readlink -f "$home_dir/.config/systemd/user/default.target.wants/octoserat.service")"
    assert_contains "$(cat "$home_dir/systemctl.log")" '--user try-restart octoserat.service'
    assert_eq 2 "$(find "$home_dir/.local/state/octoserat" -type f | wc -l)"
    assert_contains "$(run_migrate "$home_dir" "$prefix")" 'No legacy'
}

test_modified_legacy_unit_aborts_before_moving_files() {
    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' RETURN
    migration_fixture "$tmp/home" "$tmp/usr"
    printf 'custom unit\n' >> "$tmp/home/.config/systemd/user/octoserat.service"
    if run_migrate "$tmp/home" "$tmp/usr" >/dev/null 2>&1; then fail "moved custom file"; fi
    assert_file_exists "$tmp/home/.local/bin/octoserat"
    assert_eq ../octoserat.service "$(readlink "$tmp/home/.config/systemd/user/default.target.wants/octoserat.service")"
}

test_migration_failure_restores_originals() {
    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' RETURN
    migration_fixture "$tmp/home" "$tmp/usr"
    if FAKE_SYSTEMCTL_ACTIVE=1 FAKE_RESTART_FAIL=1 run_migrate "$tmp/home" "$tmp/usr" >/dev/null 2>&1; then
        fail "failed restart must fail migration"
    fi
    assert_eq ../octoserat.service "$(readlink "$tmp/home/.config/systemd/user/default.target.wants/octoserat.service")"
    ( cd "$tmp/home" && sha256sum -c .local/share/doc/octoserat/SHA256SUMS.installed )
}

test_manager_help_and_version() {
    local help version
    help="$("${ROOT_DIR}/src/octoserat" configure --help)"
    version="$("${ROOT_DIR}/src/octoserat" configure --version)"
    assert_contains "$help" 'Usage: octoserat configure'
    assert_eq "OctoSerat $(cat "$ROOT_DIR/VERSION")" "$version"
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
run_test "sudo configuration rejected" test_sudo_execution_is_rejected

run_test "incomplete wizard input cancels without saving" test_eof_cancels_wizard_without_writing_config
run_test "active scheduler reloads only a changed schedule" test_active_service_reloads_only_changed_configuration
run_test "unchanged and invalid imports preserve configuration" test_unchanged_and_invalid_import_preserve_existing_schedule
run_test "legacy migration preserves enabled state and config" test_legacy_migration_preserves_enabled_state_and_config
run_test "modified legacy overrides are preserved" test_modified_legacy_unit_aborts_before_moving_files
run_test "failed migration restores originals" test_migration_failure_restores_originals
run_test "manager help and version" test_manager_help_and_version

finish_tests
