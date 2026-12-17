#!/bin/bash

set -e

# shellcheck disable=SC1091
source dev-container-features-test-lib

check "k3d version" k3d --version
# shellcheck disable=SC2016
check "k3d path" bash -lc '[ "$(readlink -f "$(command -v k3d)")" = "/usr/local/bin/k3d" ]'
check "docker cli available" docker --version
check "kubectl cli available" kubectl version --client
check "helm cli available" helm version

reportResults
