#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source dev-container-features-test-lib
# shellcheck source=/dev/null
source "$(dirname "$0")/helpers.sh"

check "repository source names lts-6.0 channel" sources_name_channel lts-6.0
check "incus version is 6.0.x" bash -c 'incus --version | grep -q "^6\.0\."'
check "incus-base is installed from Zabbly repository" zabbly_package_installed incus-base
check "check.sh exits zero" "${INCUS_CHECK}"
check "BusyBox instance starts and receives IPv4 address" instance_starts_with_address
check "BusyBox instance is removed" remove_instance

reportResults
