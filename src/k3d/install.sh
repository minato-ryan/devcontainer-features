#!/bin/bash
# Installs the k3d CLI into /usr/local/bin/k3d (SHA-256 verified against checksums.txt)
# and generates bash, zsh, and fish shell completions.
# Designed for Debian- and Ubuntu-based Dev Containers using apt.
set -euo pipefail

MIN_VERSION="5.5.0"
RELEASES="https://github.com/k3d-io/k3d/releases"
TARGET="/usr/local/bin/k3d"
BASH_COMPLETION="/usr/local/share/bash-completion/completions/k3d"
ZSH_COMPLETION="/usr/local/share/zsh/site-functions/_k3d"
FISH_COMPLETION="/usr/share/fish/vendor_completions.d/k3d.fish"
VERSION="${VERSION:-latest}"

work_dir=""
staged_bin=""
staged_bash=""
staged_zsh=""
staged_fish=""

log() {
    echo "k3d feature: $*"
}

fail() {
    echo "k3d feature error: $*" >&2
    exit 1
}

cleanup() {
    local path
    for path in "${staged_bin}" "${staged_bash}" "${staged_zsh}" "${staged_fish}"; do
        if [ -n "${path}" ]; then
            rm -f "${path}"
        fi
    done
    if [ -n "${work_dir}" ]; then
        rm -rf "${work_dir}"
    fi
}

trap cleanup EXIT

# Check for apt-get package manager (supports Debian and Ubuntu)
if ! command -v apt-get >/dev/null 2>&1; then
    fail "only Debian- and Ubuntu-based distributions using apt are supported."
fi

# Ensure required prerequisites (curl, ca-certificates) are installed
install_prerequisites() {
    local missing=()
    command -v curl >/dev/null 2>&1 || missing+=("curl")
    if ! dpkg-query -W -f '${Status}' ca-certificates 2>/dev/null | grep -q 'install ok installed'; then
        missing+=("ca-certificates")
    fi

    if [ ${#missing[@]} -gt 0 ]; then
        log "installing missing prerequisites (${missing[*]})..."
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y
        apt-get install -y --no-install-recommends "${missing[@]}"
        rm -rf /var/lib/apt/lists/*
    fi
}

# Detect system architecture
detect_arch() {
    local machine
    machine="$(uname -m)"
    case "${machine}" in
        x86_64 | amd64) echo "amd64" ;;
        aarch64 | arm64) echo "arm64" ;;
        *) fail "unsupported architecture '${machine}'. Supported: x86_64, aarch64." ;;
    esac
}

# Prints normalized version (without leading 'v') if it matches MAJOR.MINOR.PATCH without leading zeros
normalize_version() {
    local v="${1#v}"
    local -a parts
    if [[ ! "${v}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        return 1
    fi
    IFS='.' read -r -a parts <<< "${v}"
    local part
    for part in "${parts[@]}"; do
        if [[ "${part}" =~ ^0[0-9]+$ ]]; then
            return 1
        fi
    done
    echo "${v}"
}

# Compares two semantic versions; succeeds if version $1 >= version $2
version_at_least() {
    local -a ver1 ver2
    IFS='.' read -r -a ver1 <<< "$1"
    IFS='.' read -r -a ver2 <<< "$2"
    local i
    for i in 0 1 2; do
        if (( ver1[i] > ver2[i] )); then
            return 0
        elif (( ver1[i] < ver2[i] )); then
            return 1
        fi
    done
    return 0
}

# Resolve target release version
resolve_version() {
    local requested="$1"
    local ver
    if [ "${requested}" = "latest" ]; then
        local redirect_url
        redirect_url="$(curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --retry 3 \
            -I -o /dev/null -w '%{redirect_url}' "${RELEASES}/latest")" || {
            fail "failed to resolve latest k3d release from ${RELEASES}/latest."
        }
        if [ -z "${redirect_url}" ]; then
            fail "${RELEASES}/latest did not redirect to a release."
        fi
        local tag="${redirect_url##*/}"
        tag="${tag%%[?#]*}"
        if ! ver="$(normalize_version "${tag}")"; then
            fail "latest release '${tag}' is not a valid MAJOR.MINOR.PATCH version."
        fi
    else
        if ! ver="$(normalize_version "${requested}")"; then
            fail "invalid version '${requested}'. Use 'latest' or a release version MAJOR.MINOR.PATCH (e.g. '5.9.0')."
        fi
    fi

    if ! version_at_least "${ver}" "${MIN_VERSION}"; then
        fail "version '${ver}' is not supported; minimum version is ${MIN_VERSION}."
    fi

    echo "${ver}"
}

# Fail if any target path exists as a symlink or non-regular file
check_targets() {
    local path
    for path in "${TARGET}" "${BASH_COMPLETION}" "${ZSH_COMPLETION}" "${FISH_COMPLETION}"; do
        if [ -e "${path}" ] || [ -L "${path}" ]; then
            if [ ! -f "${path}" ] || [ -L "${path}" ]; then
                fail "${path} exists and is not a regular file; remove it and retry."
            fi
        fi
    done
}

# Checks if binary reports expected version on the first line of --version
reports_version() {
    local binary="$1"
    local expected_ver="$2"
    local output first_line
    output="$("${binary}" --version 2>/dev/null)" || return 1
    first_line="${output%%$'\n'*}"
    [ "${first_line}" = "k3d version v${expected_ver}" ]
}

# Creates parent directories and returns a new mktemp path next to target $1
new_staged_file() {
    local target="$1"
    local dir="${target%/*}"
    mkdir -p "${dir}"
    mktemp "${dir}/.k3d-feature.XXXXXX"
}

# Downloads checksums.txt and k3d-linux-${arch}, verifies SHA-256, and stages binary
download_and_verify() {
    local version="$1"
    local arch="$2"
    local asset="k3d-linux-${arch}"
    local release_url="${RELEASES}/download/v${version}"

    log "downloading checksums.txt for k3d v${version}..."
    curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 3 \
        "${release_url}/checksums.txt" -o "${work_dir}/checksums.txt" || {
        fail "failed to download checksums.txt from ${release_url}/checksums.txt."
    }

    awk -v name="${asset}" \
        'NF == 2 && length($1) == 64 && $1 ~ /^[0-9a-fA-F]+$/ && ($2 == name || $2 == "_dist/" name) {
            print tolower($1) "  " name
        }' "${work_dir}/checksums.txt" > "${work_dir}/binary.sha256"

    local entries
    entries="$(wc -l < "${work_dir}/binary.sha256")"
    if [ "${entries}" -ne 1 ]; then
        fail "verification failed: checksums.txt holds ${entries} entries for ${asset}, expected 1."
    fi

    log "downloading ${asset}..."
    curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 3 \
        "${release_url}/${asset}" -o "${work_dir}/${asset}" || {
        fail "failed to download ${asset} from ${release_url}/${asset}."
    }

    log "verifying SHA-256 checksum..."
    (cd "${work_dir}" && sha256sum -c binary.sha256) || {
        fail "SHA-256 digest does not match checksums.txt."
    }

    staged_bin="$(new_staged_file "${TARGET}")"
    cp "${work_dir}/${asset}" "${staged_bin}"
    chmod 0755 "${staged_bin}"
    chown root:root "${staged_bin}"

    if ! reports_version "${staged_bin}" "${version}"; then
        fail "verification failed: downloaded binary does not report k3d version v${version}."
    fi
}

# Stages bash, zsh, and fish completion files generated by binary $1
stage_completions() {
    local binary="$1"

    staged_bash="$(new_staged_file "${BASH_COMPLETION}")"
    "${binary}" completion bash > "${staged_bash}" || fail "k3d completion bash failed."

    staged_zsh="$(new_staged_file "${ZSH_COMPLETION}")"
    "${binary}" completion zsh > "${staged_zsh}" || fail "k3d completion zsh failed."

    staged_fish="$(new_staged_file "${FISH_COMPLETION}")"
    "${binary}" completion fish > "${staged_fish}" || fail "k3d completion fish failed."

    local path
    for path in "${staged_bash}" "${staged_zsh}" "${staged_fish}"; do
        chmod 0644 "${path}"
        chown root:root "${path}"
    done
}

# Atomically moves staged binary and completion files into place
activate() {
    local version="$1"
    if [ -n "${staged_bin}" ]; then
        mv -f "${staged_bin}" "${TARGET}"
        staged_bin=""
        log "installed k3d v${version} to ${TARGET}"
    fi

    mv -f "${staged_bash}" "${BASH_COMPLETION}"
    staged_bash=""
    mv -f "${staged_zsh}" "${ZSH_COMPLETION}"
    staged_zsh=""
    mv -f "${staged_fish}" "${FISH_COMPLETION}"
    staged_fish=""
    log "installed shell completions for bash, zsh, and fish."
}

main() {
    umask 022
    log "starting installation..."

    check_targets
    install_prerequisites

    local arch version_to_install binary_for_completions
    arch="$(detect_arch)"
    version_to_install="$(resolve_version "${VERSION}")"

    work_dir="$(mktemp -d)"

    if [ -f "${TARGET}" ] && [ -x "${TARGET}" ] && reports_version "${TARGET}" "${version_to_install}"; then
        log "k3d v${version_to_install} is already installed at ${TARGET}; keeping existing binary."
        binary_for_completions="${TARGET}"
    else
        download_and_verify "${version_to_install}" "${arch}"
        binary_for_completions="${staged_bin}"
    fi

    stage_completions "${binary_for_completions}"
    activate "${version_to_install}"
    log "installation complete."
}

main "$@"
