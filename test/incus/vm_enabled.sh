#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source dev-container-features-test-lib
# shellcheck source=/dev/null
source "$(dirname "$0")/helpers.sh"

check "incus VM package is installed from Zabbly repository" zabbly_package_installed incus
check "incus-base is installed from Zabbly repository" zabbly_package_installed incus-base
check "check.sh exits zero" "${INCUS_CHECK}"
check "vscode user can run incus list without sudo" incus list
check "storage pool was created" has_storage_pool
check "managed network was created" has_managed_network
check "status record reports minimal initialization done" \
  test "$(status_field initialization)" = "done: incus admin init --minimal"

reportResults
