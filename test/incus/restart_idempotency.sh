#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source dev-container-features-test-lib
# shellcheck source=/dev/null
source "$(dirname "$0")/helpers.sh"

pid_before="$(daemon_pid)"
status_before="$(cat "${INCUS_STATUS}")"

check "re-running start.sh while daemon runs exits zero (ignores env overrides)" \
  as_root env INITIALIZE=none CHANNEL=lts-6.0 VM=true "${INCUS_START}"
check "daemon PID was not restarted" test "$(daemon_pid)" = "${pid_before}"
check "status record was not modified" test "$(cat "${INCUS_STATUS}")" = "${status_before}"

check "stopping incusd succeeds" stop_daemon
check "start.sh restarts incusd after stop (ignores INITIALIZE=none env)" \
  as_root env INITIALIZE=none "${INCUS_START}"
check "new daemon process is running with different PID" \
  bash -c "source '$(dirname "$0")/helpers.sh'; daemon_runs && test \"\$(daemon_pid)\" != '${pid_before}'"
check "status record reports started and skipped initialization" \
  test "$(status_field result):$(status_field initialization)" = "started:skipped: existing storage pool or managed network found"
check "check.sh exits zero after restart" "${INCUS_CHECK}"

reportResults
