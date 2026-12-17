## Included Dependencies

This Feature declares `dependsOn` for:

- `ghcr.io/devcontainers/features/docker-in-docker:4` with `"moby": false` (provides an isolated Docker CE daemon inside the dev container, compatible with both Debian `trixie` and Ubuntu)
- `ghcr.io/devcontainers/features/kubectl-helm-minikube:1` with `"minikube": "none"` (provides `kubectl` and `helm` without installing `minikube`)

## Usage

This Feature only installs the `k3d` CLI and shell completions (`bash`, `zsh`, and `fish`) — it does **not** automatically create or start a default cluster.

Once inside the dev container with Docker-in-Docker running, create and inspect a cluster manually:

```sh
k3d cluster create dev
kubectl cluster-info
```

## Supported Platforms and Verification

- **Platforms**: Debian and Ubuntu (`apt-get`) on `x86_64` (`amd64`) and `aarch64` (`arm64`).
- **Release verification**: `install.sh` resolves `latest` (or validates the pinned SemVer `>= 5.5.0`), downloads `k3d-linux-<arch>` and `checksums.txt` over HTTPS, and verifies the SHA-256 digest before placing `/usr/local/bin/k3d`.
