#!/usr/bin/env bash
# Shared MeoArch CLI UI template for build, install, and verification scripts.
# Provides a consistent logo banner, step progress bar, structured command
# output, failure summaries, and final artifact/timing summary without burying
# errors in noisy logs. Safe under `set -euo pipefail` and non-TTY/CI pipes.

if [[ -n "${_MEO_CLI_UI_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi
_MEO_CLI_UI_LOADED=1

MEO_UI_TOTAL_STEPS=0
MEO_UI_CURRENT_STEP=0
MEO_UI_PASSED_STEPS=0
MEO_UI_FAILED_STEPS=0
MEO_UI_SKIPPED_STEPS=0
MEO_UI_START_EPOCH="$(date +%s)"
MEO_UI_STEP_START_EPOCH="${MEO_UI_START_EPOCH}"
MEO_UI_CURRENT_TITLE=""
MEO_UI_LOG_FILE="${MEO_UI_LOG_FILE:-}"
MEO_UI_VERBOSE="${MEO_UI_VERBOSE:-1}"
MEO_UI_ARTIFACTS=()

_meo_ui_setup_colors() {
    if [[ -z "${NO_COLOR:-}" && ( -t 1 || "${MEO_UI_FORCE_COLOR:-0}" == "1" ) ]]; then
        _C_RESET=$'\033[0m'
        _C_BOLD=$'\033[1m'
        _C_DIM=$'\033[2m'
        _C_ACCENT=$'\033[38;5;183m'   # Meo lavender (#CFBDFE)
        _C_PRIMARY=$'\033[38;5;141m'  # Meo violet
        _C_GREEN=$'\033[38;5;114m'
        _C_YELLOW=$'\033[38;5;221m'
        _C_RED=$'\033[38;5;210m'
        _C_CYAN=$'\033[38;5;117m'
    else
        _C_RESET=""
        _C_BOLD=""
        _C_DIM=""
        _C_ACCENT=""
        _C_PRIMARY=""
        _C_GREEN=""
        _C_YELLOW=""
        _C_RED=""
        _C_CYAN=""
    fi
}
_meo_ui_setup_colors

_meo_ui_fmt_duration() {
    local secs="${1:-0}"
    if (( secs < 60 )); then
        printf '%ds' "$secs"
    elif (( secs < 3600 )); then
        printf '%dm%02ds' $((secs / 60)) $((secs % 60))
    else
        printf '%dh%02dm%02ds' $((secs / 3600)) $(((secs % 3600) / 60)) $((secs % 60))
    fi
}

_meo_ui_progress_bar() {
    local current="${1:-0}"
    local total="${2:-1}"
    local width=24
    if (( total <= 0 )); then total=1; fi
    if (( current > total )); then current="$total"; fi
    local pct=$(( current * 100 / total ))
    local filled=$(( current * width / total ))
    local empty=$(( width - filled ))
    local bar_fill="" bar_empty=""
    local i
    for (( i = 0; i < filled; ++i )); do bar_fill+="█"; done
    for (( i = 0; i < empty; ++i )); do bar_empty+="░"; done
    printf '%s[%s%s%s%s]%s %3d%%' \
        "${_C_DIM}" "${_C_ACCENT}" "${bar_fill}" "${_C_DIM}" "${bar_empty}" "${_C_RESET}" "${pct}"
}

meo_ui_init() {
    local title="${1:-MeoArch}"
    local subtitle="${2:-}"
    local total_steps="${3:-0}"
    MEO_UI_TOTAL_STEPS="${total_steps}"
    MEO_UI_CURRENT_STEP=0
    MEO_UI_PASSED_STEPS=0
    MEO_UI_FAILED_STEPS=0
    MEO_UI_SKIPPED_STEPS=0
    MEO_UI_START_EPOCH="$(date +%s)"
    MEO_UI_ARTIFACTS=()

    printf '\n'
    printf '%s╭──────────────────────────────────────────────────────────────╮%s\n' "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s  %s__  __            _             _     %s                      %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_ACCENT}${_C_BOLD}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s  %s|  \\/  | ___  ___ / \\   _ __ ___| |__  %s                      %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_ACCENT}${_C_BOLD}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s  %s| |\\/| |/ _ \\/ _ / _ \\ | '\''__/ __| '\''_ \\ %s                      %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_ACCENT}${_C_BOLD}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s  %s| |  | |  __/ (_) / ___ \\| | | (__| | | |%s                    %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_ACCENT}${_C_BOLD}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s  %s|_|  |_|\\___|\\___/_/   \\_\\_|  \\___|_| |_|%s                   %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_ACCENT}${_C_BOLD}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s                                                              %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    printf '%s│%s  %s%-58s%s  %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_BOLD}" "${title:0:58}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    if [[ -n "${subtitle}" ]]; then
        printf '%s│%s  %s%-58s%s  %s│%s\n' "${_C_PRIMARY}" "${_C_RESET}" "${_C_DIM}" "${subtitle:0:58}" "${_C_RESET}" "${_C_PRIMARY}" "${_C_RESET}"
    fi
    printf '%s╰──────────────────────────────────────────────────────────────╯%s\n' "${_C_PRIMARY}" "${_C_RESET}"
    if [[ -n "${MEO_UI_LOG_FILE}" ]]; then
        mkdir -p "$(dirname "${MEO_UI_LOG_FILE}")" 2>/dev/null || true
        printf '  %sLog:%s %s\n' "${_C_DIM}" "${_C_RESET}" "${MEO_UI_LOG_FILE}"
    fi
    printf '\n'
}

meo_ui_step() {
    local title="${1:-Step}"
    MEO_UI_CURRENT_STEP=$((MEO_UI_CURRENT_STEP + 1))
    MEO_UI_CURRENT_TITLE="${title}"
    MEO_UI_STEP_START_EPOCH="$(date +%s)"
    local total="${MEO_UI_TOTAL_STEPS}"
    if (( total < MEO_UI_CURRENT_STEP )); then total="${MEO_UI_CURRENT_STEP}"; fi
    local bar
    bar="$(_meo_ui_progress_bar "$((MEO_UI_CURRENT_STEP - 1))" "${total}")"
    printf '%s  %s▸ Step %d/%d%s  %s%s%s\n' \
        "${bar}" "${_C_CYAN}${_C_BOLD}" "${MEO_UI_CURRENT_STEP}" "${total}" "${_C_RESET}" \
        "${_C_BOLD}" "${title}" "${_C_RESET}"
}

meo_ui_info() {
    printf '    %s•%s %s\n' "${_C_DIM}" "${_C_RESET}" "$*"
}

meo_ui_warn() {
    printf '    %s▲%s %s%s%s\n' "${_C_YELLOW}" "${_C_RESET}" "${_C_YELLOW}" "$*" "${_C_RESET}" >&2
}

meo_ui_step_done() {
    local detail="${1:-}"
    local elapsed=$(( $(date +%s) - MEO_UI_STEP_START_EPOCH ))
    local dur
    dur="$(_meo_ui_fmt_duration "${elapsed}")"
    MEO_UI_PASSED_STEPS=$((MEO_UI_PASSED_STEPS + 1))
    local total="${MEO_UI_TOTAL_STEPS}"
    if (( total < MEO_UI_CURRENT_STEP )); then total="${MEO_UI_CURRENT_STEP}"; fi
    local bar
    bar="$(_meo_ui_progress_bar "${MEO_UI_CURRENT_STEP}" "${total}")"
    if [[ -n "${detail}" ]]; then
        printf '%s  %s✓ Step %d/%d%s  %s %s(%s · %s)%s\n' \
            "${bar}" "${_C_GREEN}${_C_BOLD}" "${MEO_UI_CURRENT_STEP}" "${total}" "${_C_RESET}" \
            "${MEO_UI_CURRENT_TITLE}" "${_C_DIM}" "${detail}" "${dur}" "${_C_RESET}"
    else
        printf '%s  %s✓ Step %d/%d%s  %s %s(%s)%s\n' \
            "${bar}" "${_C_GREEN}${_C_BOLD}" "${MEO_UI_CURRENT_STEP}" "${total}" "${_C_RESET}" \
            "${MEO_UI_CURRENT_TITLE}" "${_C_DIM}" "${dur}" "${_C_RESET}"
    fi
}

meo_ui_step_skip() {
    local reason="${1:-skipped}"
    MEO_UI_SKIPPED_STEPS=$((MEO_UI_SKIPPED_STEPS + 1))
    local total="${MEO_UI_TOTAL_STEPS}"
    if (( total < MEO_UI_CURRENT_STEP )); then total="${MEO_UI_CURRENT_STEP}"; fi
    local bar
    bar="$(_meo_ui_progress_bar "${MEO_UI_CURRENT_STEP}" "${total}")"
    printf '%s  %s○ Step %d/%d%s  %s %s(%s)%s\n' \
        "${bar}" "${_C_YELLOW}" "${MEO_UI_CURRENT_STEP}" "${total}" "${_C_RESET}" \
        "${MEO_UI_CURRENT_TITLE}" "${_C_DIM}" "${reason}" "${_C_RESET}"
}

meo_ui_step_fail() {
    local detail="${1:-failed}"
    local elapsed=$(( $(date +%s) - MEO_UI_STEP_START_EPOCH ))
    local dur
    dur="$(_meo_ui_fmt_duration "${elapsed}")"
    MEO_UI_FAILED_STEPS=$((MEO_UI_FAILED_STEPS + 1))
    local total="${MEO_UI_TOTAL_STEPS}"
    if (( total < MEO_UI_CURRENT_STEP )); then total="${MEO_UI_CURRENT_STEP}"; fi
    local bar
    bar="$(_meo_ui_progress_bar "${MEO_UI_CURRENT_STEP}" "${total}")"
    printf '%s  %s✗ Step %d/%d%s  %s %s(%s · %s)%s\n' \
        "${bar}" "${_C_RED}${_C_BOLD}" "${MEO_UI_CURRENT_STEP}" "${total}" "${_C_RESET}" \
        "${MEO_UI_CURRENT_TITLE}" "${_C_RED}" "${detail}" "${dur}" "${_C_RESET}" >&2
}

meo_ui_artifact() {
    local label="${1}"
    local path="${2}"
    MEO_UI_ARTIFACTS+=("${label}|${path}")
}

# Run a command as a tracked step with structured output and clean error box.
meo_ui_run() {
    local title="${1}"
    shift
    meo_ui_step "${title}"

    local step_log=""
    local cleanup_tmp=0
    if [[ -n "${MEO_UI_LOG_FILE}" ]]; then
        step_log="${MEO_UI_LOG_FILE}"
        mkdir -p "$(dirname "${step_log}")" 2>/dev/null || true
    else
        step_log="$(mktemp "${TMPDIR:-/tmp}/meo-step.XXXXXX.log")"
        cleanup_tmp=1
    fi

    local rc=0
    if [[ "${MEO_UI_VERBOSE}" == "1" ]]; then
        if "$@" 2>&1 | tee -a "${step_log}" | sed -u 's/^/    │ /'; then
            rc=0
        else
            rc="${PIPESTATUS[0]}"
        fi
    else
        if "$@" >>"${step_log}" 2>&1; then
            rc=0
        else
            rc=$?
        fi
    fi

    if (( rc == 0 )); then
        meo_ui_step_done
        if (( cleanup_tmp == 1 )); then rm -f "${step_log}"; fi
        return 0
    fi

    meo_ui_step_fail "exit ${rc}"
    printf '\n%s╭─ Failure Detail (%s, exit %d) ─────────────────────%s\n' \
        "${_C_RED}${_C_BOLD}" "${title}" "${rc}" "${_C_RESET}" >&2
    tail -n 25 "${step_log}" | sed 's/^/│ /' >&2 || true
    printf '%s╰─ Full log: %s%s\n\n' "${_C_RED}" "${step_log}" "${_C_RESET}" >&2
    return "${rc}"
}

meo_ui_summary() {
    local total_elapsed=$(( $(date +%s) - MEO_UI_START_EPOCH ))
    local dur
    dur="$(_meo_ui_fmt_duration "${total_elapsed}")"
    local status_color="${_C_GREEN}"
    local status_label="SUCCESS"
    if (( MEO_UI_FAILED_STEPS > 0 )); then
        status_color="${_C_RED}"
        status_label="FAILED"
    fi

    printf '\n'
    printf '%s╭──────────────────────────────────────────────────────────────╮%s\n' "${status_color}" "${_C_RESET}"
    printf '%s│%s  %s%-10s%s  passed: %-3d  skipped: %-3d  failed: %-3d  time: %-8s%s│%s\n' \
        "${status_color}" "${_C_RESET}" "${status_color}${_C_BOLD}" "${status_label}" "${_C_RESET}" \
        "${MEO_UI_PASSED_STEPS}" "${MEO_UI_SKIPPED_STEPS}" "${MEO_UI_FAILED_STEPS}" "${dur}" \
        "${status_color}" "${_C_RESET}"
    if (( ${#MEO_UI_ARTIFACTS[@]} > 0 )); then
        printf '%s├──────────────────────────────────────────────────────────────┤%s\n' "${status_color}" "${_C_RESET}"
        local entry label path
        for entry in "${MEO_UI_ARTIFACTS[@]}"; do
            label="${entry%%|*}"
            path="${entry#*|}"
            printf '%s│%s  %s%s:%s %s\n' "${status_color}" "${_C_RESET}" "${_C_BOLD}" "${label}" "${_C_RESET}" "${path}"
        done
    fi
    printf '%s╰──────────────────────────────────────────────────────────────╯%s\n\n' "${status_color}" "${_C_RESET}"
}
