# shellcheck shell=bash
# Shared helpers for incus feature tests. Sourced after dev-container-features-test-lib.

# shellcheck disable=SC2034
readonly INCUS_START="/usr/local/share/incus-feature/start.sh"
# shellcheck disable=SC2034
readonly INCUS_CHECK="/usr/local/share/incus-feature/check.sh"
readonly INCUS_STATUS="/run/incus-feature/status"
readonly INCUS_PID_FILE="/run/incus-feature/incusd.pid"
readonly INCUS_SOURCES="/etc/apt/sources.list.d/zabbly-incus.sources"
readonly INCUS_KEY="/etc/apt/keyrings/zabbly.asc"
readonly INCUS_IMAGE="feature-test"
readonly INCUS_INSTANCE="feature-test"

as_root() {
  if (($(id -u) == 0)); then
    "$@"
  else
    sudo "$@"
  fi
}

status_field() {
  local line
  [[ -r "${INCUS_STATUS}" ]] || return 0
  while IFS= read -r line; do
    if [[ "${line}" == "$1="* ]]; then
      printf '%s\n' "${line#*=}"
      return 0
    fi
  done <"${INCUS_STATUS}"
}

sources_name_channel() {
  local channel="$1"
  local codename
  # shellcheck source=/dev/null
  codename="$(. /etc/os-release && printf '%s\n' "${VERSION_CODENAME:-}")"
  grep -qx "URIs: https://pkgs.zabbly.com/incus/${channel}" "${INCUS_SOURCES}" \
    && grep -qx "Suites: ${codename}" "${INCUS_SOURCES}" \
    && grep -qx "Signed-By: ${INCUS_KEY}" "${INCUS_SOURCES}" \
    && test "$(grep -c '^URIs:' "${INCUS_SOURCES}")" = 1
}

zabbly_package_installed() {
  local version
  version="$(dpkg-query -W -f='${Version}' "$1" 2>/dev/null)" || return 1
  [[ "${version}" =~ ^1:[0-9.]+-(debian|ubuntu)[0-9.]+-[0-9]+$ ]]
}

package_absent() {
  ! dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'ok installed'
}

has_storage_pool() {
  [[ -n "$(incus storage list --format csv)" ]]
}

has_managed_network() {
  incus network list --format csv --columns nm | grep -q ',YES$'
}

daemon_pid() {
  local pid _start
  [[ -r "${INCUS_PID_FILE}" ]] || return 1
  read -r pid _start <"${INCUS_PID_FILE}" || return 1
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "${pid}"
}

daemon_runs() {
  local pid comm stat fields
  pid="$(daemon_pid)" || return 1
  [[ -r "/proc/${pid}/comm" ]] || return 1
  comm="$(cat "/proc/${pid}/comm" 2>/dev/null || true)"
  [[ "${comm}" == "incusd" ]] || return 1
  stat="$(cat "/proc/${pid}/stat" 2>/dev/null || true)"
  read -ra fields <<<"${stat##*) }"
  [[ -n "${fields[0]:-}" && "${fields[0]}" != "Z" ]]
}

stop_daemon() {
  local pid waited
  pid="$(daemon_pid)" || return 1
  as_root kill "${pid}" || return 1
  for ((waited = 0; waited < 30; waited++)); do
    if ! daemon_runs; then
      return 0
    fi
    sleep 1
  done
  return 1
}

root_or_admin_member() {
  if (($(id -u) == 0)); then
    return 0
  fi
  id -nG | tr ' ' '\n' | grep -qx incus-admin
}

no_gnupg_home() {
  [[ ! -e "${HOME}/.gnupg" ]] && ! as_root test -e /root/.gnupg
}

import_busybox_image() {
  local work arch busybox_bin
  if incus image info "${INCUS_IMAGE}" >/dev/null 2>&1; then
    return 0
  fi
  busybox_bin="$(command -v busybox || true)"
  if [[ -z "${busybox_bin}" || ! -x "${busybox_bin}" ]]; then
    as_root apt-get update >/dev/null || return 1
    as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends busybox-static >/dev/null || return 1
    busybox_bin="$(command -v busybox || printf '/bin/busybox')"
  fi

  work="$(mktemp -d)"
  mkdir -p "${work}/rootfs/bin" "${work}/rootfs/sbin" "${work}/rootfs/etc" \
    "${work}/rootfs/dev" "${work}/rootfs/proc" "${work}/rootfs/sys" "${work}/rootfs/tmp"
  cp "${busybox_bin}" "${work}/rootfs/bin/busybox"

  cat >"${work}/rootfs/etc/udhcpc.script" <<'EOF'
#!/bin/busybox sh
case "$1" in
  bound | renew) /bin/busybox ifconfig "${interface}" "${ip}" netmask "${subnet}" ;;
esac
EOF
  cat >"${work}/rootfs/sbin/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox ifconfig eth0 up
/bin/busybox udhcpc -i eth0 -s /etc/udhcpc.script -n -q -t 20
exec /bin/busybox sleep 86400
EOF
  chmod +x "${work}/rootfs/etc/udhcpc.script" "${work}/rootfs/sbin/init"

  arch="$(uname -m)"
  printf 'architecture: %s\ncreation_date: 1\nproperties:\n  description: incus feature test image\n  os: busybox\n' \
    "${arch}" >"${work}/metadata.yaml"
  tar -C "${work}" --owner=0 --group=0 -czf "${work}/image.tar.gz" metadata.yaml rootfs || return 1
  incus image import "${work}/image.tar.gz" --alias "${INCUS_IMAGE}" || return 1
  rm -rf "${work}"
}

instance_starts_with_address() {
  local waited addresses=""
  import_busybox_image || return 1
  incus launch "${INCUS_IMAGE}" "${INCUS_INSTANCE}" </dev/null || return 1
  for ((waited = 0; waited < 60; waited++)); do
    addresses="$(incus list "${INCUS_INSTANCE}" --format csv --columns s4)"
    if [[ "${addresses}" == RUNNING,*"(eth0)"* ]]; then
      return 0
    fi
    sleep 1
  done
  printf '  state and addresses after 60s: %s\n' "${addresses}"
  incus info "${INCUS_INSTANCE}" --show-log || true
  return 1
}

remove_instance() {
  incus delete --force "${INCUS_INSTANCE}"
}
