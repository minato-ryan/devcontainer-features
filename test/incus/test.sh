#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source dev-container-features-test-lib
# shellcheck source=/dev/null
source "$(dirname "$0")/helpers.sh"

check "incus is on PATH and reports a version" incus --version
check "start.sh and check.sh exist and are executable" test -x "${INCUS_START}" -a -x "${INCUS_CHECK}"
check "/var/lib/incus is mounted as a volume" mountpoint -q /var/lib/incus
check "repository source names stable channel and signing key" sources_name_channel stable
check "incus-client is installed from Zabbly repository" zabbly_package_installed incus-client
check "incus-base is installed from Zabbly repository" zabbly_package_installed incus-base
check "incus VM package is absent by default" package_absent incus
check "check.sh exits zero" "${INCUS_CHECK}"
check "status record reports started" test "$(status_field result)" = "started"
check "status record reports minimal initialization done" \
  test "$(status_field initialization)" = "done: incus admin init --minimal"
check "remote user is root or member of incus-admin" root_or_admin_member
check "remote user can run incus list without sudo" incus list
check "storage pool was created" has_storage_pool
check "managed network was created" has_managed_network
check "BusyBox instance starts and receives IPv4 address" instance_starts_with_address
check "BusyBox instance is removed" remove_instance
check "install left no .gnupg directory in HOME or /root" no_gnupg_home

reportResults
