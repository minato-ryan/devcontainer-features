#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source dev-container-features-test-lib
# shellcheck source=/dev/null
source "$(dirname "$0")/helpers.sh"

pools_and_networks() {
  incus storage list --format csv --columns nD
  incus network list --format csv --columns ntm
}

check "check.sh exits zero" "${INCUS_CHECK}"
check "status record reports initialize none" \
  test "$(status_field initialization)" = "not requested (initialize is none)"
check "no storage pool exists initially" bash -c '! incus storage list --format csv | grep -q .'
check "no managed network exists initially" bash -c '! incus network list --format csv --columns nm | grep -q ",YES$"'

preseed="$(mktemp)"
cat >"${preseed}" <<'PRESEED'
networks:
  - name: devbr0
    type: bridge
    config:
      ipv4.address: 10.77.0.1/24
      ipv4.nat: "true"
      ipv6.address: none
storage_pools:
  - name: data
    driver: dir
profiles:
  - name: default
    devices:
      root:
        path: /
        pool: data
        type: disk
      eth0:
        name: eth0
        network: devbr0
        type: nic
PRESEED

check "preseed applies cleanly" bash -c "incus admin init --preseed <'${preseed}'"
after_first="$(pools_and_networks)"
check "pool data and bridge devbr0 exist" bash -c 'incus storage show data >/dev/null && incus network show devbr0 >/dev/null'
check "re-applying identical preseed succeeds" bash -c "incus admin init --preseed <'${preseed}'"
check "pools and networks remain identical" test "$(pools_and_networks)" = "${after_first}"
check "re-running start.sh exits zero" as_root "${INCUS_START}"
check "re-running start.sh leaves pools and networks unchanged" test "$(pools_and_networks)" = "${after_first}"
check "BusyBox instance starts and receives IPv4 address" instance_starts_with_address
check "BusyBox instance is removed" remove_instance

rm -f "${preseed}"
reportResults
