#!/usr/bin/env bash
# postStartCommand check for the incus Dev Container Feature (runs as remoteUser).
# Waits for the entrypoint status record and verifies the remote user can query incusd.
set -euo pipefail

export LC_ALL="C"

readonly STATUS_FILE="/run/incus-feature/status"
readonly START_SCRIPT="/usr/local/share/incus-feature/start.sh"
readonly LOG_FILE="/var/log/incus/incusd.log"
readonly WAIT_SECONDS=240
readonly CONNECT_SECONDS=20

client_dir=""

log() {
  printf 'incus: %s\n' "$*"
}

fail() {
  printf 'incus: error: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "${client_dir}" ]]; then
    rm -rf "${client_dir}"
  fi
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

pid1_start_time() {
  local stat fields
  stat="$(</proc/1/stat)"
  read -ra fields <<<"${stat##*) }"
  printf '%s\n' "${fields[19]}"
}

wait_for_status() {
  local start recorded waited owner
  start="$(pid1_start_time)"
  owner="$(stat -c '%u' /proc/1)"

  for ((waited = 0; waited < WAIT_SECONDS; waited++)); do
    recorded="$(status_field start)"
    if [[ "${recorded}" == "${start}" ]]; then
      return 0
    fi
    if [[ "${owner}" != "0" ]]; then
      fail "${STATUS_FILE} has no record for this container start and PID 1 is UID ${owner} (not root), so the entrypoint did not start incusd; use remoteUser or run 'sudo ${START_SCRIPT}'."
    fi
    sleep 1
  done

  fail "timed out after ${WAIT_SECONDS}s waiting for ${STATUS_FILE}; see container log and ${LOG_FILE}."
}

main() {
  local result reason initialization output version user

  wait_for_status
  result="$(status_field result)"
  reason="$(status_field reason)"

  if [[ "${result}" != "started" ]]; then
    fail "Incus daemon is not running (${result:-unknown}): ${reason}; log: ${LOG_FILE}; status: ${STATUS_FILE}"
  fi

  trap cleanup EXIT
  client_dir="$(mktemp -d)"
  export INCUS_CONF="${client_dir}"

  if ! output="$(timeout "${CONNECT_SECONDS}" incus query /1.0 2>&1)"; then
    printf '%s\n' "${output}" >&2
    user="$(id -un 2>/dev/null || id -u)"
    fail "cannot connect to Incus daemon as '${user}' (non-root users must belong to incus-admin); log: ${LOG_FILE}; status: ${STATUS_FILE}"
  fi

  version="$(incus --version)"
  initialization="$(status_field initialization)"
  if [[ "${initialization}" == failed:* ]]; then
    log "error: initial setup ${initialization}; run 'incus admin init' manually"
  fi

  log "Incus ${version} answers; initialization: ${initialization}; status: ${STATUS_FILE}"
}

main "$@"
