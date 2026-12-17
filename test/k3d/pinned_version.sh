#!/bin/bash

set -e

# shellcheck disable=SC1091
source dev-container-features-test-lib

check "k3d pinned version" bash -lc 'k3d --version | grep -F "k3d version v5.8.3"'
check "kubectl cli available" kubectl version --client
check "helm cli available" helm version

reportResults
