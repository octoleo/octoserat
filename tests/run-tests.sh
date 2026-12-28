#!/usr/bin/env bash

set -Eeuo pipefail

readonly TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd)"
readonly TEST_FILES=(
    "${TEST_DIR}/test_config.sh"
    "${TEST_DIR}/test_scheduler.sh"
    "${TEST_DIR}/test_stages.sh"
    "${TEST_DIR}/test_triggers.sh"
    "${TEST_DIR}/test_cli.sh"
    "${TEST_DIR}/test_manager.sh"
    "${TEST_DIR}/test_commands.sh"
)

printf 'OctoSerat Bash test suite\n'
printf 'Bash: %s\n\n' "${BASH_VERSION}"

for script in "${ROOT_DIR}/src/octoserat" "${ROOT_DIR}/lib/octoserat/configure" "${TEST_DIR}"/*.sh; do
    bash -n "$script"
done

for test_file in "${TEST_FILES[@]}"; do
    printf '\n==> %s\n' "$(basename "$test_file")"
    bash "$test_file"
done

printf '\nAll OctoSerat tests passed.\n'
