#!/usr/bin/env bash
# Install, update, configure, or uninstall OctoSerat for the current user.

set -Eeuo pipefail
shopt -s extglob

readonly OCTOSERAT_MANAGER_VERSION="2.2.0"
readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SOURCE_COMMAND="${SCRIPT_DIR}/src/octoserat"
readonly SOURCE_UNIT="${SCRIPT_DIR}/systemd/octoserat.service"
readonly SOURCE_README="${SCRIPT_DIR}/README.md"
readonly SOURCE_EXAMPLE="${SCRIPT_DIR}/config/octoserat.conf.example"

readonly INSTALL_HOME="${HOME}"
readonly BIN_DIR="${INSTALL_HOME}/.local/bin"
readonly CONFIG_DIR="${INSTALL_HOME}/.config/octoserat"
readonly USER_UNIT_DIR="${INSTALL_HOME}/.config/systemd/user"
readonly RUNTIME_DIR="${INSTALL_HOME}/.local/state/octoserat"
readonly DOC_DIR="${INSTALL_HOME}/.local/share/doc/octoserat"
readonly INSTALLED_COMMAND="${BIN_DIR}/octoserat"
readonly INSTALLED_CONFIG="${CONFIG_DIR}/octoserat.conf"
readonly INSTALLED_UNIT="${USER_UNIT_DIR}/octoserat.service"
readonly INSTALLED_MANIFEST="${DOC_DIR}/SHA256SUMS.installed"
readonly ENABLED_SYMLINK="${USER_UNIT_DIR}/default.target.wants/octoserat.service"

RECONFIGURE=0
NON_INTERACTIVE=0
UNINSTALL=0
ASSUME_YES=0
SUPPLIED_CONFIG=""
SELECTED_CONFIG=""
CONFIG_CHANGED=0
RUNTIME_CHANGED=0
UNIT_CHANGED=0
LAST_INSTALL_CHANGED=0
SERVICE_WAS_ACTIVE=0
declare -a TEMP_FILES=()
declare -A WIZARD_PRIMARY_UNITS=()

# Existing configuration entries captured for the edit wizard. The manager
# sources the trusted OctoSerat config with capture functions in place, so the
# original shell declarations become editable data without needing a parser.
declare -a EDIT_KIND=()
declare -a EDIT_UNIT=()
declare -a EDIT_RUN=()
declare -a EDIT_OFF=()
declare -a EDIT_MAX_OFF=()
declare -a EDIT_SCHEDULE=()
declare -a EDIT_DAY=()
declare -a EDIT_START=()
declare -a EDIT_END=()
declare -a EDIT_DEPENDENCIES=()
declare -a EDIT_DEP_START=()
declare -a EDIT_DEP_STOP=()

cleanup() {
    local file
    for file in "${TEMP_FILES[@]}"; do
        [[ -n "$file" ]] && rm -f -- "$file"
    done
}
trap cleanup EXIT

log() {
    printf '[OctoSerat] %s\n' "$*"
}

prompt_log() {
    printf '[OctoSerat] %s\n' "$*" >&2
}

fail() {
    printf '[OctoSerat] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF_USAGE'
Usage: ./octoserat.sh [OPTIONS]

With no options, OctoSerat installs or updates the current user's runtime,
then creates, edits, preserves, or extends the existing configuration.

Options:
  --config FILE       Install and validate an existing configuration
  --reconfigure       Default the existing-service edit question to yes
  --non-interactive   Update runtime files and preserve an existing config
  --uninstall         Stop OctoSerat and remove all OctoSerat user files
  --yes               Confirm --uninstall without an interactive prompt
  --version           Show the manager version
  -h, --help          Show this help

Every successful install/update verifies SHA-256 hashes and atomically refreshes
~/.local/bin/octoserat from src/octoserat. If octoserat.service was already
active and installed content changed, the manager restarts it automatically.
It never starts or enables an inactive OctoSerat service.

When a configuration already exists, the manager asks whether current services
should be edited, then whether more services should be appended. Existing values
are displayed as defaults, so pressing Enter preserves them.

Run this script as the user who owns the target systemd user services. Do not
use sudo.
EOF_USAGE
}

parse_duration() {
    local value="$1"
    local number multiplier

    [[ "$value" =~ ^([0-9]+)([smhd]?)$ ]] || return 1
    number="${BASH_REMATCH[1]}"
    case "${BASH_REMATCH[2]}" in
        ''|s) multiplier=1 ;;
        m) multiplier=60 ;;
        h) multiplier=3600 ;;
        d) multiplier=86400 ;;
        *) return 1 ;;
    esac
    printf '%d\n' "$((10#$number * multiplier))"
}

validate_unit_name() {
    [[ "$1" =~ ^[-A-Za-z0-9_.@:+]+\.service$ ]]
}

validate_time_of_day() {
    [[ "$1" =~ ^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$ ]]
}

normalize_weekday() {
    case "${1,,}" in
        1|mon|monday) printf 'Monday\n' ;;
        2|tue|tues|tuesday) printf 'Tuesday\n' ;;
        3|wed|wednesday) printf 'Wednesday\n' ;;
        4|thu|thur|thurs|thursday) printf 'Thursday\n' ;;
        5|fri|friday) printf 'Friday\n' ;;
        6|sat|saturday) printf 'Saturday\n' ;;
        7|sun|sunday) printf 'Sunday\n' ;;
        *) return 1 ;;
    esac
}

trim() {
    local value="$1"
    value="${value##+([[:space:]])}"
    value="${value%%+([[:space:]])}"
    printf '%s\n' "$value"
}

prompt_required() {
    local prompt="$1" default_value="${2:-}" value=""

    while [[ -z "$value" ]]; do
        if [[ -n "$default_value" ]]; then
            read -r -p "$prompt [$default_value]: " value
            value="${value:-$default_value}"
        else
            read -r -p "$prompt" value
        fi
        value="$(trim "$value")"
    done
    printf '%s\n' "$value"
}

prompt_duration() {
    local prompt="$1" default_value="${2:-}" require_positive="${3:-false}"
    local value seconds

    while true; do
        if [[ -n "$default_value" ]]; then
            read -r -p "$prompt [$default_value]: " value
            value="${value:-$default_value}"
        else
            read -r -p "$prompt: " value
        fi

        if seconds="$(parse_duration "$value")"; then
            if [[ "$require_positive" == "true" ]] && ((seconds == 0)); then
                prompt_log "The duration must be greater than zero."
                continue
            fi
            printf '%s\n' "$value"
            return 0
        fi
        prompt_log "Use a whole number followed optionally by s, m, h, or d."
    done
}

prompt_time() {
    local prompt="$1" default_value="${2:-}" value

    while true; do
        if [[ -n "$default_value" ]]; then
            read -r -p "$prompt [$default_value]: " value
            value="${value:-$default_value}"
        else
            read -r -p "$prompt (HH:MM): " value
        fi
        value="$(trim "$value")"
        if validate_time_of_day "$value"; then
            printf '%s\n' "$value"
            return 0
        fi
        prompt_log "Enter a 24-hour time such as 08:30 or 21:05."
    done
}

prompt_yes_no() {
    local prompt="$1" default_answer="${2:-n}" answer suffix='[y/N]'
    [[ "$default_answer" == "y" ]] && suffix='[Y/n]'

    while true; do
        read -r -p "$prompt $suffix: " answer
        answer="${answer:-$default_answer}"
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no) return 1 ;;
            *) prompt_log "Answer yes or no." ;;
        esac
    done
}

prompt_service_type() {
    local default_type="${1:-interval}" answer default_number
    [[ "$default_type" == "timed" ]] && default_number=2 || default_number=1

    while true; do
        printf '\nService type:\n' >&2
        printf '  1) Interval rotation (run/off/repeat)\n' >&2
        printf '  2) Fixed time (daily, weekly, or monthly window)\n' >&2
        read -r -p "Choose service type [$default_number]: " answer
        answer="${answer:-$default_number}"
        case "${answer,,}" in
            1|interval|repeat|repeatable) printf 'interval\n'; return 0 ;;
            2|fixed|timed|time) printf 'timed\n'; return 0 ;;
            *) prompt_log "Choose 1 or 2." ;;
        esac
    done
}

prompt_schedule_type() {
    local default_schedule="${1:-daily}" answer default_number
    case "$default_schedule" in
        weekly) default_number=2 ;;
        monthly) default_number=3 ;;
        *) default_number=1 ;;
    esac

    while true; do
        printf '\nFixed-time recurrence:\n' >&2
        printf '  1) Every day\n' >&2
        printf '  2) One day every week\n' >&2
        printf '  3) One date every month\n' >&2
        read -r -p "Choose recurrence [$default_number]: " answer
        answer="${answer:-$default_number}"
        case "${answer,,}" in
            1|daily|day) printf 'daily\n'; return 0 ;;
            2|weekly|week) printf 'weekly\n'; return 0 ;;
            3|monthly|month) printf 'monthly\n'; return 0 ;;
            *) prompt_log "Choose 1, 2, or 3." ;;
        esac
    done
}

prompt_weekday() {
    local default_value="${1:-}" value normalized
    while true; do
        if [[ -n "$default_value" ]]; then
            read -r -p "Day of week [$default_value]: " value
            value="${value:-$default_value}"
        else
            read -r -p 'Day of week (for example Friday): ' value
        fi
        if normalized="$(normalize_weekday "$(trim "$value")")"; then
            printf '%s\n' "$normalized"
            return 0
        fi
        prompt_log "Enter Monday through Sunday, or a number from 1 to 7."
    done
}

prompt_month_day() {
    local default_value="${1:-}" value
    while true; do
        if [[ -n "$default_value" ]]; then
            read -r -p "Day of month [$default_value]: " value
            value="${value:-$default_value}"
        else
            read -r -p 'Day of month (1-31): ' value
        fi
        value="$(trim "$value")"
        if [[ "$value" =~ ^([1-9]|[12][0-9]|3[01])$ ]]; then
            printf '%d\n' "$((10#$value))"
            return 0
        fi
        prompt_log "Enter a number from 1 to 31. Months without that date are skipped."
    done
}

normalize_dependencies() {
    local raw="$1" part
    local -a parts=()

    raw="${raw//,/ }"
    read -r -a parts <<< "$raw"
    for part in "${parts[@]}"; do
        printf '%s ' "$part"
    done
}

validate_dependencies() {
    local primary="$1" dependencies="$2" dependency
    declare -A seen=()

    for dependency in $dependencies; do
        validate_unit_name "$dependency" || {
            prompt_log "Invalid dependency unit: $dependency"
            return 1
        }
        [[ "$dependency" != "$primary" ]] || {
            prompt_log "$primary cannot depend on itself."
            return 1
        }
        [[ -z "${seen[$dependency]+x}" ]] || {
            prompt_log "$dependency was listed more than once."
            return 1
        }
        seen["$dependency"]=1
    done
}

prompt_dependencies() {
    local primary="$1" default_value="${2:-}" raw dependencies

    while true; do
        if [[ -n "$default_value" ]]; then
            read -r -p "Dependencies, comma/space separated [$default_value] (use '-' for none): " raw
            [[ -n "$raw" ]] || raw="$default_value"
        else
            read -r -p 'Dependencies, comma/space separated (leave empty for none): ' raw
        fi
        [[ "$raw" == "-" ]] && raw=""
        dependencies="$(normalize_dependencies "$raw")"
        dependencies="${dependencies% }"
        validate_dependencies "$primary" "$dependencies" && {
            printf '%s\n' "$dependencies"
            return 0
        }
    done
}

append_dependency_options() {
    local output_file="$1" dependencies="$2" dep_start="$3" dep_stop="$4"

    [[ -n "$dependencies" ]] || return 0
    {
        printf ' \\\n    --dependencies %q \\\n' "$dependencies"
        printf '    --dependency-startup %q \\\n' "$dep_start"
        printf '    --dependency-shutdown %q' "$dep_stop"
    } >> "$output_file"
}

append_interval_config() {
    local output_file="$1" unit="$2" run_duration="$3" off_duration="$4"
    local max_off_duration="$5" dependencies="$6" dep_start="$7" dep_stop="$8"

    {
        printf '\noctoserat_service \\\n'
        printf '    --unit %q \\\n' "$unit"
        printf '    --run %q \\\n' "$run_duration"
        printf '    --off %q \\\n' "$off_duration"
        printf '    --max-off %q' "$max_off_duration"
    } >> "$output_file"
    append_dependency_options "$output_file" "$dependencies" "$dep_start" "$dep_stop"
    printf '\n' >> "$output_file"
}

append_timed_config() {
    local output_file="$1" unit="$2" schedule="$3" day="$4"
    local start_time="$5" end_time="$6" dependencies="$7" dep_start="$8" dep_stop="$9"

    {
        printf '\noctoserat_timed_service \\\n'
        printf '    --unit %q \\\n' "$unit"
        printf '    --schedule %q \\\n' "$schedule"
        if [[ -n "$day" ]]; then
            printf '    --day %q \\\n' "$day"
        fi
        printf '    --start %q \\\n' "$start_time"
        printf '    --end %q' "$end_time"
    } >> "$output_file"
    append_dependency_options "$output_file" "$dependencies" "$dep_start" "$dep_stop"
    printf '\n' >> "$output_file"
}

reset_edit_entries() {
    EDIT_KIND=()
    EDIT_UNIT=()
    EDIT_RUN=()
    EDIT_OFF=()
    EDIT_MAX_OFF=()
    EDIT_SCHEDULE=()
    EDIT_DAY=()
    EDIT_START=()
    EDIT_END=()
    EDIT_DEPENDENCIES=()
    EDIT_DEP_START=()
    EDIT_DEP_STOP=()
}

capture_interval_entry() {
    local unit="" run_duration="" off_duration="" max_off_duration=""
    local dependencies="" dep_start="0" dep_stop="0" index

    while (($# > 0)); do
        case "$1" in
            --unit) unit="${2:-}"; shift 2 ;;
            --run) run_duration="${2:-}"; shift 2 ;;
            --off) off_duration="${2:-}"; shift 2 ;;
            --max-off) max_off_duration="${2:-}"; shift 2 ;;
            --dependencies) dependencies="${2:-}"; shift 2 ;;
            --dependency-startup) dep_start="${2:-}"; shift 2 ;;
            --dependency-shutdown) dep_stop="${2:-}"; shift 2 ;;
            *) fail "cannot edit config with unknown octoserat_service option: $1" ;;
        esac
    done

    [[ -n "$max_off_duration" ]] || max_off_duration="$off_duration"
    index="${#EDIT_KIND[@]}"
    EDIT_KIND[index]="interval"
    EDIT_UNIT[index]="$unit"
    EDIT_RUN[index]="$run_duration"
    EDIT_OFF[index]="$off_duration"
    EDIT_MAX_OFF[index]="$max_off_duration"
    EDIT_SCHEDULE[index]=""
    EDIT_DAY[index]=""
    EDIT_START[index]=""
    EDIT_END[index]=""
    EDIT_DEPENDENCIES[index]="$dependencies"
    EDIT_DEP_START[index]="$dep_start"
    EDIT_DEP_STOP[index]="$dep_stop"
}

capture_timed_entry() {
    local unit="" schedule="" day="" start_time="" end_time=""
    local dependencies="" dep_start="0" dep_stop="0" index

    while (($# > 0)); do
        case "$1" in
            --unit) unit="${2:-}"; shift 2 ;;
            --schedule) schedule="${2:-}"; shift 2 ;;
            --day) day="${2:-}"; shift 2 ;;
            --start) start_time="${2:-}"; shift 2 ;;
            --end) end_time="${2:-}"; shift 2 ;;
            --dependencies) dependencies="${2:-}"; shift 2 ;;
            --dependency-startup) dep_start="${2:-}"; shift 2 ;;
            --dependency-shutdown) dep_stop="${2:-}"; shift 2 ;;
            *) fail "cannot edit config with unknown octoserat_timed_service option: $1" ;;
        esac
    done

    index="${#EDIT_KIND[@]}"
    EDIT_KIND[index]="timed"
    EDIT_UNIT[index]="$unit"
    EDIT_RUN[index]=""
    EDIT_OFF[index]=""
    EDIT_MAX_OFF[index]=""
    EDIT_SCHEDULE[index]="$schedule"
    EDIT_DAY[index]="$day"
    EDIT_START[index]="$start_time"
    EDIT_END[index]="$end_time"
    EDIT_DEPENDENCIES[index]="$dependencies"
    EDIT_DEP_START[index]="$dep_start"
    EDIT_DEP_STOP[index]="$dep_stop"
}

# Load an existing trusted OctoSerat configuration into editable arrays. The
# config is sourced with capture functions replacing the real scheduler
# registration functions, preserving declaration order and original values.
load_edit_entries() {
    local config_file="$1" unit

    reset_edit_entries
    octoserat_service() { capture_interval_entry "$@"; }
    octoserat_timed_service() { capture_timed_entry "$@"; }
    # shellcheck disable=SC1090
    source "$config_file"
    unset -f octoserat_service octoserat_timed_service

    ((${#EDIT_KIND[@]} > 0)) || fail "existing configuration contains no services"

    WIZARD_PRIMARY_UNITS=()
    for unit in "${EDIT_UNIT[@]}"; do
        [[ -n "$unit" ]] || fail "existing configuration contains a service without --unit"
        WIZARD_PRIMARY_UNITS["$unit"]=1
    done
}

# Read existing generated/trusted shell config so the add wizard can reject a
# duplicate before final validation.
collect_existing_units() {
    load_edit_entries "$1"
}

prompt_unique_unit() {
    local default_value="${1:-}" unit
    while true; do
        unit="$(prompt_required 'Primary user service' "$default_value")"
        if ! validate_unit_name "$unit"; then
            prompt_log "Enter a valid systemd .service unit name."
            continue
        fi
        if [[ -n "${WIZARD_PRIMARY_UNITS[$unit]+x}" ]]; then
            prompt_log "$unit has already been configured."
            continue
        fi
        printf '%s\n' "$unit"
        return 0
    done
}

build_interactive_config() {
    local output_file="$1" mode="${2:-replace}"
    local service_type unit dependencies dep_start dep_stop
    local run_duration off_duration max_off_duration off_seconds max_off_seconds
    local schedule day start_time end_time service_count=0

    if [[ "$mode" == "replace" ]]; then
        cat > "$output_file" <<'EOF_CONFIG'
# OctoSerat service schedule configuration.
# Generated by the interactive manager.
#
# This is a trusted shell configuration. Keep it private to your user.
EOF_CONFIG
        WIZARD_PRIMARY_UNITS=()
    else
        {
            printf '\n# Services appended by the OctoSerat manager on %s.\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        } >> "$output_file"
    fi

    log "Configure the user services OctoSerat should manage."
    log "Service names must be visible to: systemctl --user"

    while true; do
        service_type="$(prompt_service_type)"
        unit="$(prompt_unique_unit)"

        if [[ "$service_type" == "interval" ]]; then
            run_duration="$(prompt_duration 'How long should it run?' '' true)"
            off_duration="$(prompt_duration 'Preferred off time?' '' false)"
            while true; do
                max_off_duration="$(prompt_duration 'Maximum off time?' "$off_duration" false)"
                off_seconds="$(parse_duration "$off_duration")"
                max_off_seconds="$(parse_duration "$max_off_duration")"
                if ((max_off_seconds < off_seconds)); then
                    prompt_log "Maximum off time must be at least the preferred off time."
                    continue
                fi
                break
            done
        else
            schedule="$(prompt_schedule_type)"
            day=""
            case "$schedule" in
                weekly) day="$(prompt_weekday)" ;;
                monthly) day="$(prompt_month_day)" ;;
            esac
            start_time="$(prompt_time 'Primary start time')"
            while true; do
                end_time="$(prompt_time 'Primary end time')"
                [[ "$end_time" != "$start_time" ]] && break
                prompt_log "Start and end time cannot be equal."
            done
        fi

        dependencies="$(prompt_dependencies "$unit")"
        dep_start="0"
        dep_stop="0"
        if [[ -n "$dependencies" ]]; then
            dep_start="$(prompt_duration 'How long before the primary should dependencies start?' '0' false)"
            dep_stop="$(prompt_duration 'Delay before stopping dependencies?' '0' false)"
        fi

        if [[ "$service_type" == "interval" ]]; then
            append_interval_config "$output_file" "$unit" "$run_duration" "$off_duration" \
                "$max_off_duration" "$dependencies" "$dep_start" "$dep_stop"
        else
            append_timed_config "$output_file" "$unit" "$schedule" "$day" "$start_time" \
                "$end_time" "$dependencies" "$dep_start" "$dep_stop"
        fi

        WIZARD_PRIMARY_UNITS["$unit"]=1
        ((service_count += 1))
        printf '\n'
        prompt_yes_no 'Add another service?' n || break
    done

    ((service_count > 0)) || fail "at least one service is required"
}

edit_existing_config() {
    local input_file="$1" output_file="$2"
    local index old_unit service_type unit dependencies dep_start dep_stop
    local run_duration off_duration max_off_duration off_seconds max_off_seconds
    local schedule day start_time end_time

    load_edit_entries "$input_file"

    cat > "$output_file" <<'EOF_CONFIG'
# OctoSerat service schedule configuration.
# Updated by the interactive manager.
#
# This is a trusted shell configuration. Keep it private to your user.
EOF_CONFIG

    log "Editing ${#EDIT_KIND[@]} existing service declaration(s)."
    log "Press Enter at a prompt to keep the value shown in brackets."

    for ((index = 0; index < ${#EDIT_KIND[@]}; index++)); do
        old_unit="${EDIT_UNIT[index]}"
        printf '\n' >&2
        prompt_log "Service $((index + 1)) of ${#EDIT_KIND[@]}: $old_unit"

        # Temporarily release this service's current unit name so keeping the
        # default does not look like a duplicate. All other existing and newly
        # edited units remain reserved.
        unset 'WIZARD_PRIMARY_UNITS[$old_unit]'

        service_type="$(prompt_service_type "${EDIT_KIND[index]}")"
        unit="$(prompt_unique_unit "$old_unit")"

        if [[ "$service_type" == "interval" ]]; then
            run_duration="$(prompt_duration 'How long should it run?' "${EDIT_RUN[index]:-1m}" true)"
            off_duration="$(prompt_duration 'Preferred off time?' "${EDIT_OFF[index]:-10m}" false)"
            while true; do
                max_off_duration="$(prompt_duration 'Maximum off time?' "${EDIT_MAX_OFF[index]:-${off_duration}}" false)"
                off_seconds="$(parse_duration "$off_duration")"
                max_off_seconds="$(parse_duration "$max_off_duration")"
                if ((max_off_seconds < off_seconds)); then
                    prompt_log "Maximum off time must be at least the preferred off time."
                    continue
                fi
                break
            done
        else
            schedule="$(prompt_schedule_type "${EDIT_SCHEDULE[index]:-daily}")"
            day=""
            case "$schedule" in
                weekly) day="$(prompt_weekday "${EDIT_DAY[index]:-Monday}")" ;;
                monthly) day="$(prompt_month_day "${EDIT_DAY[index]:-1}")" ;;
            esac
            start_time="$(prompt_time 'Primary start time' "${EDIT_START[index]:-08:00}")"
            while true; do
                end_time="$(prompt_time 'Primary end time' "${EDIT_END[index]:-09:00}")"
                [[ "$end_time" != "$start_time" ]] && break
                prompt_log "Start and end time cannot be equal."
            done
        fi

        dependencies="$(prompt_dependencies "$unit" "${EDIT_DEPENDENCIES[index]}")"
        dep_start="0"
        dep_stop="0"
        if [[ -n "$dependencies" ]]; then
            dep_start="$(prompt_duration 'How long before the primary should dependencies start?' "${EDIT_DEP_START[index]:-0}" false)"
            dep_stop="$(prompt_duration 'Delay before stopping dependencies?' "${EDIT_DEP_STOP[index]:-0}" false)"
        fi

        if [[ "$service_type" == "interval" ]]; then
            append_interval_config "$output_file" "$unit" "$run_duration" "$off_duration" \
                "$max_off_duration" "$dependencies" "$dep_start" "$dep_stop"
        else
            append_timed_config "$output_file" "$unit" "$schedule" "$day" "$start_time" \
                "$end_time" "$dependencies" "$dep_start" "$dep_stop"
        fi

        WIZARD_PRIMARY_UNITS["$unit"]=1
    done
}

validate_config() {
    local config_file="$1"
    HOME="$INSTALL_HOME" "$SOURCE_COMMAND" --config "$config_file" --check
}

sha256_file() {
    sha256sum -- "$1" | awk '{print $1}'
}

backup_existing_config() {
    local timestamp backup
    [[ -e "$INSTALLED_CONFIG" ]] || return 0

    timestamp="$(date '+%Y%m%d-%H%M%S')"
    backup="${INSTALLED_CONFIG}.${timestamp}.bak"
    cp -p -- "$INSTALLED_CONFIG" "$backup"
    log "Backed up existing configuration to $backup"
}

# Install one file without ever exposing a partially written destination.
# The source and staged copy are SHA-256 verified before the final atomic move,
# then the destination is verified again after the move.
atomic_install_file() {
    local source_file="$1" destination_file="$2" mode="$3" label="$4"
    local destination_dir staged_file source_hash staged_hash installed_hash current_hash=""

    LAST_INSTALL_CHANGED=0
    destination_dir="$(dirname -- "$destination_file")"
    [[ -d "$destination_dir" ]] || install -d -m 0755 "$destination_dir"

    source_hash="$(sha256_file "$source_file")"
    if [[ -f "$destination_file" ]]; then
        current_hash="$(sha256_file "$destination_file")"
    fi

    if [[ "$current_hash" == "$source_hash" ]]; then
        chmod "$mode" "$destination_file"
        log "Verified $label: $source_hash"
        return 0
    fi

    staged_file="$(mktemp "${destination_dir}/.octoserat.XXXXXX")"
    TEMP_FILES+=("$staged_file")
    install -m "$mode" "$source_file" "$staged_file"

    staged_hash="$(sha256_file "$staged_file")"
    [[ "$staged_hash" == "$source_hash" ]] || \
        fail "SHA-256 mismatch while staging $label"

    mv -f -- "$staged_file" "$destination_file"
    chmod "$mode" "$destination_file"
    staged_file=""

    installed_hash="$(sha256_file "$destination_file")"
    [[ "$installed_hash" == "$source_hash" ]] || \
        fail "SHA-256 mismatch after installing $label"

    LAST_INSTALL_CHANGED=1
    log "Updated $label: $installed_hash"
    return 0
}

write_installed_manifest() {
    local manifest_source
    manifest_source="$(mktemp)"
    TEMP_FILES+=("$manifest_source")

    {
        printf '%s  %s\n' "$(sha256_file "$INSTALLED_COMMAND")" ".local/bin/octoserat"
        printf '%s  %s\n' "$(sha256_file "$INSTALLED_UNIT")" ".config/systemd/user/octoserat.service"
        printf '%s  %s\n' "$(sha256_file "${DOC_DIR}/README.md")" ".local/share/doc/octoserat/README.md"
        printf '%s  %s\n' "$(sha256_file "${DOC_DIR}/octoserat.conf.example")" ".local/share/doc/octoserat/octoserat.conf.example"
    } > "$manifest_source"

    atomic_install_file "$manifest_source" "$INSTALLED_MANIFEST" 0644 \
        "installed SHA-256 manifest" >/dev/null
}

user_manager_available() {
    command -v systemctl >/dev/null 2>&1
}

capture_service_state() {
    SERVICE_WAS_ACTIVE=0
    user_manager_available || return 0

    if systemctl --user is-active --quiet octoserat.service >/dev/null 2>&1; then
        SERVICE_WAS_ACTIVE=1
    fi
}

reload_user_manager() {
    user_manager_available || {
        log "systemctl is unavailable; run 'systemctl --user daemon-reload' later."
        return 0
    }

    if systemctl --user daemon-reload; then
        log "Reloaded the systemd user manager."
    else
        log "Could not reload the user manager now; run 'systemctl --user daemon-reload' later."
    fi
}

restart_active_service_if_needed() {
    local restart_required=0

    ((RUNTIME_CHANGED == 1)) && restart_required=1
    ((UNIT_CHANGED == 1)) && restart_required=1
    ((CONFIG_CHANGED == 1)) && restart_required=1

    ((SERVICE_WAS_ACTIVE == 1 && restart_required == 1)) || return 0

    if systemctl --user restart octoserat.service; then
        log "Restarted the active OctoSerat user service with the updated runtime."
    else
        fail "files were updated, but the active OctoSerat service could not be restarted"
    fi
}

install_files() {
    local selected_config="$1"

    install -d -m 0755 "$BIN_DIR" "$USER_UNIT_DIR" "$DOC_DIR"
    install -d -m 0700 "$CONFIG_DIR" "$RUNTIME_DIR"

    atomic_install_file "$SOURCE_COMMAND" "$INSTALLED_COMMAND" 0755 "runtime"
    ((LAST_INSTALL_CHANGED == 0)) || RUNTIME_CHANGED=1

    atomic_install_file "$SOURCE_UNIT" "$INSTALLED_UNIT" 0644 "systemd user unit"
    ((LAST_INSTALL_CHANGED == 0)) || UNIT_CHANGED=1

    if [[ "$selected_config" != "$INSTALLED_CONFIG" ]]; then
        atomic_install_file "$selected_config" "$INSTALLED_CONFIG" 0600 "configuration" >/dev/null
    else
        chmod 0600 "$INSTALLED_CONFIG"
    fi

    atomic_install_file "$SOURCE_README" "${DOC_DIR}/README.md" 0644 "README" >/dev/null
    atomic_install_file "$SOURCE_EXAMPLE" "${DOC_DIR}/octoserat.conf.example" 0644 \
        "example configuration" >/dev/null

    write_installed_manifest
    reload_user_manager
}

validate_source_tree() {
    [[ -x "$SOURCE_COMMAND" ]] || fail "missing executable: $SOURCE_COMMAND"
    [[ -r "$SOURCE_UNIT" ]] || fail "missing unit file: $SOURCE_UNIT"
    [[ -r "$SOURCE_README" ]] || fail "missing README: $SOURCE_README"
    [[ -r "$SOURCE_EXAMPLE" ]] || fail "missing example config: $SOURCE_EXAMPLE"
    command -v sha256sum >/dev/null 2>&1 || fail "sha256sum is required"

    bash -n "$SOURCE_COMMAND" || fail "runtime source failed Bash syntax validation"
    bash -n "${BASH_SOURCE[0]}" || fail "manager source failed Bash syntax validation"
}

confirm_uninstall() {
    ((ASSUME_YES == 1)) && return 0

    printf '\n'
    prompt_log "This removes the OctoSerat runtime, user unit, configuration,"
    prompt_log "configuration backups, state, and installed documentation."
    prompt_yes_no 'Uninstall OctoSerat completely?' n
}

uninstall_octoserat() {
    confirm_uninstall || {
        log "Uninstall cancelled."
        return 0
    }

    if user_manager_available; then
        systemctl --user disable --now octoserat.service >/dev/null 2>&1 || true
        systemctl --user reset-failed octoserat.service >/dev/null 2>&1 || true
    fi

    rm -f -- "$ENABLED_SYMLINK" "$INSTALLED_UNIT" "$INSTALLED_COMMAND"
    rm -rf -- "$CONFIG_DIR" "$RUNTIME_DIR" "$DOC_DIR"

    # Remove parent directories only when OctoSerat was their final entry.
    rmdir --ignore-fail-on-non-empty "$BIN_DIR" 2>/dev/null || true
    rmdir --ignore-fail-on-non-empty "$USER_UNIT_DIR/default.target.wants" 2>/dev/null || true
    rmdir --ignore-fail-on-non-empty "$USER_UNIT_DIR" 2>/dev/null || true
    rmdir --ignore-fail-on-non-empty "${INSTALL_HOME}/.config/systemd" 2>/dev/null || true
    rmdir --ignore-fail-on-non-empty "${INSTALL_HOME}/.local/state" 2>/dev/null || true
    rmdir --ignore-fail-on-non-empty "${INSTALL_HOME}/.local/share/doc" 2>/dev/null || true

    reload_user_manager
    log "OctoSerat was completely removed from $INSTALL_HOME."
}

parse_manager_arguments() {
    while (($# > 0)); do
        case "$1" in
            --config)
                (($# >= 2)) || fail "--config requires a file path"
                SUPPLIED_CONFIG="$2"
                shift 2
                ;;
            --reconfigure)
                RECONFIGURE=1
                shift
                ;;
            --non-interactive)
                NON_INTERACTIVE=1
                shift
                ;;
            --uninstall)
                UNINSTALL=1
                shift
                ;;
            --yes)
                ASSUME_YES=1
                shift
                ;;
            --version)
                printf 'OctoSerat manager %s\n' "$OCTOSERAT_MANAGER_VERSION"
                exit 0
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *) fail "unknown option: $1" ;;
        esac
    done
}

ensure_not_root() {
    if ((EUID == 0)) && [[ "${OCTOSERAT_MANAGER_TEST_MODE:-0}" != "1" ]]; then
        fail "do not run this manager as root or with sudo; run it as the target user"
    fi
    if [[ -n "${SUDO_USER:-}" && "${OCTOSERAT_MANAGER_TEST_MODE:-0}" != "1" ]]; then
        fail "sudo was detected; run ./octoserat.sh directly as the target user"
    fi
}

select_configuration() {
    local temp_config edit_default="n"

    if [[ -n "$SUPPLIED_CONFIG" ]]; then
        [[ -r "$SUPPLIED_CONFIG" ]] || fail "configuration is not readable: $SUPPLIED_CONFIG"
        if [[ ! -e "$INSTALLED_CONFIG" ]] || ! cmp -s -- "$SUPPLIED_CONFIG" "$INSTALLED_CONFIG"; then
            CONFIG_CHANGED=1
        fi
        SELECTED_CONFIG="$SUPPLIED_CONFIG"
        return 0
    fi

    if [[ -e "$INSTALLED_CONFIG" ]]; then
        if ((NON_INTERACTIVE == 1)); then
            ((RECONFIGURE == 0)) || fail "--reconfigure cannot be used with --non-interactive"
            log "Preserving existing configuration: $INSTALLED_CONFIG" >&2
            SELECTED_CONFIG="$INSTALLED_CONFIG"
            return 0
        fi

        ((RECONFIGURE == 1)) && edit_default="y"
        temp_config="$(mktemp)"
        TEMP_FILES+=("$temp_config")
        cp -p -- "$INSTALLED_CONFIG" "$temp_config"

        if prompt_yes_no 'Existing configuration found. Change existing services?' "$edit_default"; then
            edit_existing_config "$INSTALLED_CONFIG" "$temp_config"
            CONFIG_CHANGED=1
        fi

        if prompt_yes_no 'Add more services?' n; then
            if ((CONFIG_CHANGED == 0)); then
                collect_existing_units "$temp_config"
            fi
            build_interactive_config "$temp_config" append
            CONFIG_CHANGED=1
        fi

        if ((CONFIG_CHANGED == 1)); then
            SELECTED_CONFIG="$temp_config"
        else
            log "Preserving existing configuration: $INSTALLED_CONFIG"
            SELECTED_CONFIG="$INSTALLED_CONFIG"
        fi
        return 0
    fi

    ((NON_INTERACTIVE == 0)) || fail "no configuration exists for non-interactive installation"
    temp_config="$(mktemp)"
    TEMP_FILES+=("$temp_config")
    build_interactive_config "$temp_config" replace
    CONFIG_CHANGED=1
    SELECTED_CONFIG="$temp_config"
}

main() {
    local selected_config

    parse_manager_arguments "$@"
    ensure_not_root

    if ((UNINSTALL == 1)); then
        [[ -z "$SUPPLIED_CONFIG" ]] || fail "--uninstall cannot be combined with --config"
        ((RECONFIGURE == 0)) || fail "--uninstall cannot be combined with --reconfigure"
        ((NON_INTERACTIVE == 0)) || fail "--uninstall cannot be combined with --non-interactive"
        uninstall_octoserat
        return 0
    fi

    ((ASSUME_YES == 0)) || fail "--yes is only valid with --uninstall"
    validate_source_tree
    capture_service_state

    select_configuration
    selected_config="$SELECTED_CONFIG"

    log "Validating configuration before installation/update..."
    validate_config "$selected_config" || fail "configuration validation failed"

    ((CONFIG_CHANGED == 0)) || backup_existing_config
    install_files "$selected_config"
    restart_active_service_if_needed

    printf '\n'
    log "Installation/update complete."
    log "Runtime source SHA-256: $(sha256_file "$SOURCE_COMMAND")"
    log "Installed runtime SHA-256: $(sha256_file "$INSTALLED_COMMAND")"
    log "Review: $INSTALLED_CONFIG"
    log "Validate: $INSTALLED_COMMAND --config $INSTALLED_CONFIG --check"

    if ((SERVICE_WAS_ACTIVE == 1)); then
        log "The existing OctoSerat service remains active."
    else
        log "OctoSerat was not enabled or started."
        log "Start: systemctl --user enable --now octoserat.service"
    fi

    log "Logs: journalctl --user -u octoserat.service -f"
    log "Uninstall: ./octoserat.sh --uninstall"
}

main "$@"
