#!/usr/bin/env bash

set -uo pipefail

TEST_COUNT=0
TEST_FAILURES=0

pass() {
    printf 'ok - %s\n' "$1"
}

fail() {
    printf 'not ok - %s\n' "$1" >&2
    if [[ -n "${2:-}" ]]; then
        printf '  %s\n' "$2" >&2
    fi
    return 1
}

assert_eq() {
    local expected="$1"
    local actual="$2"
    local message="${3:-values should be equal}"

    [[ "$actual" == "$expected" ]] || fail "$message" "expected: [$expected], actual: [$actual]"
}

assert_ne() {
    local unexpected="$1"
    local actual="$2"
    local message="${3:-values should differ}"

    [[ "$actual" != "$unexpected" ]] || fail "$message" "unexpected value: [$actual]"
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-text should contain expected value}"

    [[ "$haystack" == *"$needle"* ]] || fail "$message" "missing: [$needle]"
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-text should not contain value}"

    [[ "$haystack" != *"$needle"* ]] || fail "$message" "unexpected: [$needle]"
}

assert_file_exists() {
    local file="$1"
    [[ -f "$file" ]] || fail "file should exist" "$file"
}

assert_executable() {
    local file="$1"
    [[ -x "$file" ]] || fail "file should be executable" "$file"
}

assert_status_success() {
    local status="$1"
    local message="${2:-command should succeed}"
    ((status == 0)) || fail "$message" "status: $status"
}

assert_status_failure() {
    local status="$1"
    local message="${2:-command should fail}"
    ((status != 0)) || fail "$message" "status: $status"
}

run_test() {
    local name="$1"
    local function_name="$2"
    local output status

    ((TEST_COUNT += 1))
    set +e
    output="$( (set -Eeuo pipefail; "$function_name") 2>&1 )"
    status=$?
    set -e

    if ((status == 0)); then
        pass "$name"
    else
        ((TEST_FAILURES += 1))
        printf 'not ok - %s\n' "$name" >&2
        while IFS= read -r line; do
            printf '  %s\n' "$line" >&2
        done <<< "$output"
    fi
}

finish_tests() {
    printf '\n%d test(s), %d failure(s)\n' "$TEST_COUNT" "$TEST_FAILURES"
    ((TEST_FAILURES == 0))
}
