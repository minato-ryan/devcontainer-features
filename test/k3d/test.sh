#!/bin/bash

set -e

# shellcheck disable=SC1091
source dev-container-features-test-lib

check "k3d version" k3d --version
# shellcheck disable=SC2016
check "k3d path" bash -lc '[ "$(readlink -f "$(command -v k3d)")" = "/usr/local/bin/k3d" ]'
# shellcheck disable=SC2016
check "k3d ownership and mode" bash -lc '[ "$(stat -c "%U:%G %a" /usr/local/bin/k3d)" = "root:root 755" ]'
check "k3d bash completion" test -s /usr/local/share/bash-completion/completions/k3d
check "k3d zsh completion" test -s /usr/local/share/zsh/site-functions/_k3d
check "k3d fish completion" test -s /usr/share/fish/vendor_completions.d/k3d.fish
check "docker cli available" docker --version
check "kubectl cli available" kubectl version --client
check "helm cli available" helm version

reportResults
