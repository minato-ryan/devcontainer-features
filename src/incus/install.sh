#!/usr/bin/env bash
# Installs Incus from the Zabbly package repository, trusting only Zabbly's signing key
# pinned by its full fingerprint, configures the remote user in the incus-admin group,
# and installs the feature's entrypoint and start-check scripts.
# Runs as root at image build time; options arrive as CHANNEL, VM, and INITIALIZE.
set -euo pipefail

CHANNEL="${CHANNEL-stable}"
VM="${VM-false}"
INITIALIZE="${INITIALIZE-minimal}"
readonly REMOTE_USER="${_REMOTE_USER:-root}"

readonly KEY_URL="https://pkgs.zabbly.com/key.asc"
readonly ZABBLY_FINGERPRINT="4EFC590696CB15B87C73A3AD82CC8797C838DCFD"
readonly REPO_BASE="https://pkgs.zabbly.com/incus"
readonly KEY_FILE="/etc/apt/keyrings/zabbly.asc"
readonly SOURCES_FILE="/etc/apt/sources.list.d/zabbly-incus.sources"

readonly SHARE_DIR="/usr/local/share/incus-feature"
readonly SETTINGS_FILE="${SHARE_DIR}/settings"
readonly START_SCRIPT="${SHARE_DIR}/start.sh"
readonly CHECK_SCRIPT="${SHARE_DIR}/check.sh"
readonly LOG_DIR="/var/log/incus"
readonly ADMIN_GROUP="incus-admin"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

export DEBIAN_FRONTEND=noninteractive

log() {
  printf 'incus: %s\n' "$*"
}

fail() {
  printf 'incus: error: %s\n' "$*" >&2
  exit 1
}

# --- Validation. Nothing mutates the image until options, platform, and user pass.

validate_options() {
  if [[ ! "${CHANNEL}" =~ ^(stable|lts-7\.0|lts-6\.0)$ ]]; then
    fail "invalid channel $(printf '%q' "${CHANNEL}"): use stable, lts-7.0, or lts-6.0."
  fi
  if [[ ! "${VM}" =~ ^(true|false)$ ]]; then
    fail "invalid vm $(printf '%q' "${VM}"): use true or false."
  fi
  if [[ ! "${INITIALIZE}" =~ ^(minimal|none)$ ]]; then
    fail "invalid initialize $(printf '%q' "${INITIALIZE}"): use minimal or none."
  fi
  readonly CHANNEL VM INITIALIZE
}

OS_ID=""
CODENAME=""
ARCH=""

detect_platform() {
  [[ -r /etc/os-release ]] \
    || fail "cannot read /etc/os-release to detect the distribution."
  # shellcheck source=/dev/null
  OS_ID="$(. /etc/os-release && printf '%s\n' "${ID:-}")"
  case "${OS_ID}" in
    debian | ubuntu) ;;
    *) fail "unsupported distribution '${OS_ID:-unknown}': Zabbly packages support Debian and Ubuntu only." ;;
  esac

  command -v apt-get >/dev/null 2>&1 \
    || fail "apt-get is required on '${OS_ID}'."
  command -v dpkg >/dev/null 2>&1 \
    || fail "dpkg is required on '${OS_ID}'."

  # shellcheck source=/dev/null
  CODENAME="$(. /etc/os-release && printf '%s\n' "${VERSION_CODENAME:-}")"
  [[ "${CODENAME}" =~ ^[a-z0-9]+$ ]] \
    || fail "VERSION_CODENAME '${CODENAME}' in /etc/os-release is missing or invalid; use a released Debian or Ubuntu image."

  ARCH="$(dpkg --print-architecture)"
  case "${ARCH}" in
    amd64 | arm64) ;;
    *) fail "unsupported architecture '${ARCH}': Zabbly packages support amd64 and arm64 only." ;;
  esac
}

check_remote_user() {
  id "${REMOTE_USER}" >/dev/null 2>&1 \
    || fail "remote user '${REMOTE_USER}' does not exist in the image; create the user before installing this feature."
}

# --- Prerequisites, installed from the image's own repositories only when missing.

GPG=""
find_gpg() {
  GPG="$(command -v gpg || command -v gpg2 || true)"
}

install_prerequisites() {
  local missing=()
  find_gpg
  command -v curl >/dev/null 2>&1 || missing+=(curl)
  [[ -s /etc/ssl/certs/ca-certificates.crt ]] || missing+=(ca-certificates)
  [[ -n "${GPG}" ]] || missing+=(gnupg)

  if ((${#missing[@]} == 0)); then
    return 0
  fi

  log "installing prerequisites: ${missing[*]}"
  apt-get update \
    || fail "apt-get update failed while installing prerequisites."
  apt-get install -y --no-install-recommends "${missing[@]}" \
    || fail "failed to install prerequisites: ${missing[*]}."
  find_gpg
  [[ -n "${GPG}" ]] || fail "gpg is still missing after installing prerequisites."
}

# --- Signing key: verify pinned primary fingerprint in an isolated temporary GNUPGHOME.

GNUPG_TMP=""
cleanup() {
  if [[ -n "${GNUPG_TMP}" && -d "${GNUPG_TMP}" ]]; then
    if command -v gpgconf >/dev/null 2>&1; then
      GNUPGHOME="${GNUPG_TMP}" gpgconf --kill all >/dev/null 2>&1 || true
    fi
    rm -rf "${GNUPG_TMP}"
  fi
}

install_key() {
  local key_file exported records primaries first kind fingerprint
  GNUPG_TMP="$(mktemp -d /tmp/incus-gnupg.XXXXXXXXXX)"
  chmod 0700 "${GNUPG_TMP}"
  export GNUPGHOME="${GNUPG_TMP}"
  key_file="${GNUPG_TMP}/key.asc"
  exported="${GNUPG_TMP}/exported.asc"

  log "downloading Zabbly signing key from ${KEY_URL}"
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 "${KEY_URL}" -o "${key_file}" \
    || fail "could not download signing key from ${KEY_URL}."

  records="$("${GPG}" --batch --show-keys --with-colons "${key_file}" 2>/dev/null)" \
    || fail "the file at ${KEY_URL} does not contain a readable OpenPGP key."

  primaries="$(grep -cE '^(pub|sec):' <<<"${records}" || true)"
  first="$(
    awk -F: '$1 == "pub" || $1 == "sec" { kind = $1; next } kind && $1 == "fpr" { print kind, $10; exit }' \
      <<<"${records}"
  )"
  kind="${first%% *}"
  fingerprint="${first#* }"

  if [[ "${primaries}" != "1" || "${kind}" != "pub" || "${fingerprint}" != "${ZABBLY_FINGERPRINT}" ]]; then
    fail "signing key verification failed: expected 1 public primary key with fingerprint ${ZABBLY_FINGERPRINT}, found ${primaries} (${kind:-none}: ${fingerprint:-none})."
  fi

  "${GPG}" --batch --quiet --import "${key_file}"
  "${GPG}" --batch --armor --export "${ZABBLY_FINGERPRINT}" >"${exported}"
  [[ -s "${exported}" ]] || fail "exporting verified key ${ZABBLY_FINGERPRINT} produced an empty file."

  mkdir -p "$(dirname "${KEY_FILE}")"
  install -m 0644 "${exported}" "${KEY_FILE}"

  cleanup
  GNUPG_TMP=""
  unset GNUPGHOME
  log "verified Zabbly signing key ${ZABBLY_FINGERPRINT}"
}

# --- Repository & packages.

write_repository() {
  log "configuring Zabbly repository ${REPO_BASE}/${CHANNEL} (suite ${CODENAME}, ${ARCH})"
  mkdir -p "$(dirname "${SOURCES_FILE}")"
  cat >"${SOURCES_FILE}" <<EOF
Enabled: yes
Types: deb
URIs: ${REPO_BASE}/${CHANNEL}
Suites: ${CODENAME}
Components: main
Architectures: ${ARCH}
Signed-By: ${KEY_FILE}
EOF
  chmod 0644 "${SOURCES_FILE}"
  apt-get update \
    || fail "apt-get update failed for ${REPO_BASE}/${CHANNEL} (suite '${CODENAME}'); verify the release is supported by Zabbly."
}

channel_version() {
  local line
  local fields=()
  while IFS= read -r line; do
    IFS='|' read -ra fields <<<"${line}"
    if [[ "${fields[2]:-}" == *" ${REPO_BASE}/${CHANNEL} "* ]]; then
      printf '%s\n' "${fields[1]//[[:space:]]/}"
      return 0
    fi
  done < <(apt-cache madison "$1")
}

install_incus() {
  local version pkg
  local names=(incus-client incus-base)
  local packages=()

  # Keep incus (VM package) synced across channel changes if already installed.
  if [[ "${VM}" == "true" ]] || dpkg-query -W -f='${db:Status-Status}' incus 2>/dev/null | grep -qx installed; then
    names+=(incus)
  fi

  version="$(channel_version incus-base)"
  [[ -n "${version}" ]] \
    || fail "${REPO_BASE}/${CHANNEL} offers no incus-base package for ${CODENAME} (${ARCH})."

  for pkg in "${names[@]}"; do
    packages+=("${pkg}=${version}")
  done

  # Satisfy systemd-sysusers dependency without pulling full systemd into minimal images.
  if ! command -v systemd-sysusers >/dev/null 2>&1 \
    && apt-cache show systemd-standalone-sysusers >/dev/null 2>&1; then
    packages+=(systemd-standalone-sysusers)
  fi

  # Prefer nftables explicitly so managed bridges work even if iptables is already present.
  packages+=(nftables)

  log "installing ${packages[*]}"
  apt-get install -y --no-install-recommends --allow-downgrades "${packages[@]}" \
    || fail "failed to install Incus packages (${packages[*]})."
}

grant_remote_user() {
  if ! getent group "${ADMIN_GROUP}" >/dev/null; then
    groupadd --system "${ADMIN_GROUP}"
  fi
  if [[ "${REMOTE_USER}" == "root" ]]; then
    log "remote user is root; no extra group membership required"
    return 0
  fi
  log "adding '${REMOTE_USER}' to group '${ADMIN_GROUP}'"
  usermod -aG "${ADMIN_GROUP}" "${REMOTE_USER}"
}

install_runtime_scripts() {
  mkdir -p "${SHARE_DIR}" "${LOG_DIR}"
  printf 'initialize=%s\nremoteUser=%s\n' "${INITIALIZE}" "${REMOTE_USER}" >"${SETTINGS_FILE}"
  chmod 0644 "${SETTINGS_FILE}"
  install -m 0755 "${SCRIPT_DIR}/start.sh" "${START_SCRIPT}"
  install -m 0755 "${SCRIPT_DIR}/check.sh" "${CHECK_SCRIPT}"
}

clean_caches() {
  apt-get clean
  rm -rf /var/lib/apt/lists/*
}

main() {
  validate_options
  detect_platform
  check_remote_user
  trap cleanup EXIT
  umask 022
  install_prerequisites
  install_key
  write_repository
  install_incus
  grant_remote_user
  install_runtime_scripts
  clean_caches
  log "done"
}

main "$@"
