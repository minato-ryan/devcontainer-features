#!/usr/bin/env bash
# Entrypoint for the incus Dev Container Feature (runs as root on container start).
# Starts incusd if needed, optionally runs `incus admin init --minimal`, records
# status in /run/incus-feature/status, and always exits 0 so the container command runs.
set -euo pipefail
umask 022

export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export LC_ALL="C"

readonly SETTINGS_FILE="/usr/local/share/incus-feature/settings"
readonly RUN_DIR="/run/incus-feature"
readonly STATUS_FILE="${RUN_DIR}/status"
readonly PID_FILE="${RUN_DIR}/incusd.pid"
readonly CLIENT_DIR="${RUN_DIR}/client"
readonly QUERY_ERR_FILE="${RUN_DIR}/query.err"
readonly DAEMON_SCRIPT="/opt/incus/lib/systemd/incusd"
readonly DAEMON_NAME="incusd"
readonly ADMIN_GROUP="incus-admin"
readonly LOG_DIR="/var/log/incus"
readonly LOG_FILE="${LOG_DIR}/incusd.log"
readonly OUTPUT_FILE="${LOG_DIR}/incusd.out"

readonly WAIT_SECONDS=60
readonly INIT_SECONDS=120
readonly QUERY_SECONDS=20

export INCUS_CONF="${CLIENT_DIR}"

initialize=""
remote_user=""
result=""
reason=""
initialization=""
step="starting"

log() {
  printf 'incus: %s\n' "$*"
}

# Field 22 of /proc/1/stat identifies this container boot even if /run persists across restarts.
pid1_start_time() {
  local stat fields
  stat="$(</proc/1/stat)"
  read -ra fields <<<"${stat##*) }"
  printf '%s\n' "${fields[19]}"
}

write_status() {
  local start tmp_file
  start="$(pid1_start_time)" || return
  mkdir -p "${RUN_DIR}" || return
  tmp_file="${STATUS_FILE}.tmp"
  {
    printf 'start=%s\n' "${start}"
    printf 'result=%s\n' "${result}"
    printf 'reason=%s\n' "${reason}"
    printf 'initialization=%s\n' "${initialization}"
    printf 'remoteUser=%s\n' "${remote_user}"
    printf 'log=%s\n' "${LOG_FILE}"
  } >"${tmp_file}" || return
  mv -f "${tmp_file}" "${STATUS_FILE}"
}

# Always exit 0 so Dev Container startup is never aborted if incusd fails.
# shellcheck disable=SC2317
handle_exit() {
  if [[ -z "${result}" ]]; then
    result="failed"
    reason="entrypoint stopped while ${step}; see container log and ${LOG_DIR}"
    log "error: ${reason}"
    write_status || true
  fi
  exit 0
}

finish() {
  step="writing status record"
  result="$1"
  reason="${*:2}"
  write_status || log "error: could not write ${STATUS_FILE}"
  log "${result}: ${reason}"
  exit 0
}

read_settings() {
  local line
  step="reading ${SETTINGS_FILE}"
  while IFS= read -r line; do
    case "${line}" in
      initialize=*) initialize="${line#initialize=}" ;;
      remoteUser=*) remote_user="${line#remoteUser=}" ;;
    esac
  done <"${SETTINGS_FILE}"

  case "${initialize}" in
    minimal | none) ;;
    *) finish failed "${SETTINGS_FILE} has unknown initialize value '${initialize}'; rebuild the container." ;;
  esac
}

status_field() {
  local line
  if [[ ! -r "${STATUS_FILE}" ]]; then
    return 0
  fi
  while IFS= read -r line; do
    if [[ "${line}" == "$1="* ]]; then
      printf '%s\n' "${line#*=}"
      return 0
    fi
  done <"${STATUS_FILE}"
}

recorded_as_started() {
  local start recorded_result current
  start="$(status_field start)"
  recorded_result="$(status_field result)"
  current="$(pid1_start_time)"
  [[ "${start}" == "${current}" && "${recorded_result}" == "started" ]]
}

daemon_answers() {
  timeout 5 incus query /1.0 >/dev/null 2>&1
}

daemon_runs() {
  local pid start current comm stat fields
  [[ -r "${PID_FILE}" ]] || return 1
  read -r pid start <"${PID_FILE}" || return 1
  current="$(pid1_start_time)"
  [[ "${start}" == "${current}" ]] || return 1
  [[ "${pid}" =~ ^[0-9]+$ && -r "/proc/${pid}/comm" ]] || return 1
  comm="$(cat "/proc/${pid}/comm" 2>/dev/null || true)"
  [[ "${comm}" == "${DAEMON_NAME}" ]] || return 1
  stat="$(cat "/proc/${pid}/stat" 2>/dev/null || true)"
  read -ra fields <<<"${stat##*) }"
  [[ -n "${fields[0]:-}" && "${fields[0]}" != "Z" ]]
}

start_daemon() {
  local deadline pid current
  deadline=$((SECONDS + WAIT_SECONDS))

  if ! daemon_runs; then
    step="starting ${DAEMON_NAME}"
    [[ -x "${DAEMON_SCRIPT}" ]] \
      || finish failed "${DAEMON_SCRIPT} is missing or not executable; rebuild the container."
    log "starting ${DAEMON_NAME} (log: ${LOG_FILE})"
    mkdir -p "${RUN_DIR}" "${LOG_DIR}"
    "${DAEMON_SCRIPT}" --group "${ADMIN_GROUP}" --logfile "${LOG_FILE}" </dev/null >"${OUTPUT_FILE}" 2>&1 &
    pid=$!
    current="$(pid1_start_time)"
    printf '%s %s\n' "${pid}" "${current}" >"${PID_FILE}"
  fi

  step="waiting for ${DAEMON_NAME} to answer"
  while ((SECONDS < deadline)); do
    if daemon_answers; then
      return 0
    fi
    if ! daemon_runs; then
      finish failed "${DAEMON_NAME} exited before answering; see ${LOG_FILE} and ${OUTPUT_FILE}"
    fi
    sleep 1
  done

  finish failed "${DAEMON_NAME} is running but did not answer within ${WAIT_SECONDS}s; see ${LOG_FILE}"
}

apply_initialization() {
  local pools networks errors output
  if [[ "${initialize}" != "minimal" ]]; then
    initialization="not requested (initialize is ${initialize})"
    return 0
  fi

  step="checking existing storage pools and networks"
  if ! pools="$(timeout "${QUERY_SECONDS}" incus storage list --format csv 2>"${QUERY_ERR_FILE}")"; then
    errors="$(<"${QUERY_ERR_FILE}")"
    initialization="failed: cannot list storage pools: ${errors//$'\n'/ }"
    log "error: ${initialization}"
    return 0
  fi

  if ! networks="$(timeout "${QUERY_SECONDS}" incus network list --format csv --columns nm 2>"${QUERY_ERR_FILE}")"; then
    errors="$(<"${QUERY_ERR_FILE}")"
    initialization="failed: cannot list networks: ${errors//$'\n'/ }"
    log "error: ${initialization}"
    return 0
  fi

  if [[ -n "${pools}" ]] || grep -q ',YES$' <<<"${networks}"; then
    initialization="skipped: existing storage pool or managed network found"
    return 0
  fi

  step="running incus admin init --minimal"
  log "initializing Incus with incus admin init --minimal"
  if output="$(timeout "${INIT_SECONDS}" incus admin init --minimal 2>&1)"; then
    initialization="done: incus admin init --minimal"
  else
    initialization="failed: incus admin init --minimal: ${output//$'\n'/ }"
    log "error: ${initialization}"
  fi
}

main() {
  local uid
  uid="$(id -u)"
  if ((uid != 0)); then
    log "entrypoint skipped: must run as root (current UID ${uid})"
    exit 0
  fi

  trap handle_exit EXIT
  read_settings
  step="creating ${RUN_DIR}"
  mkdir -p "${RUN_DIR}" "${CLIENT_DIR}"

  if recorded_as_started && daemon_answers; then
    result="started"
    log "${DAEMON_NAME} already answers; nothing changed"
    exit 0
  fi

  if ! daemon_answers; then
    start_daemon
  fi

  apply_initialization
  finish started "${DAEMON_NAME} answers"
}

main "$@"
