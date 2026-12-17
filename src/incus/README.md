
# Incus (incus)

Installs Incus from the Zabbly package repository and starts the Incus daemon in a privileged dev container, enabling system containers (and optional VMs) with persistent volume storage.

## Example Usage

```json
"features": {
    "ghcr.io/minato-ryan/devcontainer-features/incus:1": {}
}
```

## Options

| Options Id | Description | Type | Default Value |
|-----|-----|-----|-----|
| channel | Zabbly release channel to install Incus from: 'stable' (current feature release) or a long-term support series ('lts-7.0', 'lts-6.0'). Older host kernels may require 'lts-6.0'. | string | stable |
| vm | Install the 'incus' package with bundled QEMU for virtual machine support instead of 'incus-base' (containers only). Virtual machines require /dev/kvm from the host. | boolean | false |
| initialize | Initialization strategy when no storage pool or managed network exists: 'minimal' runs 'incus admin init --minimal'; 'none' leaves initialization to the user (e.g. via preseed). | string | minimal |

## Overview

This Feature installs [Incus](https://linuxcontainers.org/incus/) from the [Zabbly package repository](https://github.com/zabbly/incus) and starts `incusd` automatically in a privileged dev container, allowing you to run system containers (and virtual machines when `vm` is `true`) inside your workspace:

```bash
incus launch images:debian/13 demo
incus exec demo -- bash
incus list
```

## Security Considerations

- **Privileged container**: The Feature enables `privileged: true` and `init: true`. Nested instances require writable cgroups, unmasked system paths, network bridges, and (for VMs) `/dev/kvm`. A privileged container can access host resources and escalate to host root—only use this Feature in trusted environments.
- **`incus-admin` group**: The container's `remoteUser` is added to `incus-admin`, granting full control over `incusd` (which runs as root).
- **External APT repository**: Adds `pkgs.zabbly.com` signed by Zabbly's OpenPGP key, verified during build against its pinned primary fingerprint (`4EFC590696CB15B87C73A3AD82CC8797C838DCFD`).

## Channels & Host Kernel Compatibility

- `channel` selects the Zabbly series: `stable` (default, latest feature release), `lts-7.0`, or `lts-6.0`. Zabbly publishes only the newest build per channel, so individual patch versions are not pinned.
- **Host kernel**: Nested instances share the Docker host's kernel. Older hosts that do not meet `stable` kernel requirements should select `lts-6.0`.
- **Downgrades**: A `/var/lib/incus` volume initialized by a newer Incus release cannot be opened by an older series. Switching to an older channel requires deleting the `incus-data-${devcontainerId}` volume first.

## Startup Lifecycle

- `init: true` ensures zombie helper processes left by `incusd` are reaped cleanly.
- The entrypoint (`/usr/local/share/incus-feature/start.sh`) launches `incusd` with socket group `incus-admin`, logs to `/var/log/incus/incusd.log`, and records startup status in `/run/incus-feature/status`.
- When `initialize` is `minimal` (default) and no storage pool or managed network exists yet, `start.sh` runs `incus admin init --minimal` (creating a `dir` storage pool on `/var/lib/incus` and the `incusbr0` NAT bridge). Existing pools or managed networks are left untouched.
- The `postStartCommand` (`/usr/local/share/incus-feature/check.sh`) waits for startup to finish and verifies that `remoteUser` can reach `incusd`.
- If `incusd` stops later, restart it manually with `sudo /usr/local/share/incus-feature/start.sh`.

## Custom Initialization (Preseed)

Set `"initialize": "none"` and run `incus admin init --preseed` after `check.sh` in `postCreateCommand`:

```jsonc
{
    "features": {
        "ghcr.io/minato-ryan/devcontainer-features/incus:1": {
            "initialize": "none"
        }
    },
    "postCreateCommand": "/usr/local/share/incus-feature/check.sh && incus admin init --preseed < .devcontainer/incus.yaml"
}
```

Example `.devcontainer/incus.yaml`:

```yaml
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
```

## Persistence

Instances, images, storage pools (`dir` driver), and the Incus database persist across container rebuilds in the named Docker volume `incus-data-${devcontainerId}` mounted at `/var/lib/incus`.

## Limitations & OS Support

- **Nested cgroup limits**: Inside a container, `limits.memory` / `limits.cpu` and other cgroup-enforced instance limits may be ignored or rejected because cgroup controllers cannot be delegated when `incusd`'s own cgroup contains processes.
- **Container shutdown**: Stopping the dev container terminates running Incus instances immediately; run `incus stop --all` beforehand to shut them down cleanly.
- **Docker-in-Docker coexistence**: Running `dockerd` inside the same dev container sets the packet filter forwarding policy to `DROP`, which can block Incus bridge traffic; see Incus's [firewall documentation](https://linuxcontainers.org/incus/docs/main/howto/network_bridge_firewalld/) for workarounds.
- **`init: true` requirement**: Because `init` cannot be disabled from `devcontainer.json`, base images whose own entrypoint must run as PID 1 (such as systemd images) are incompatible.
- **Virtual machines (`vm: true`)**: Running VMs requires `/dev/kvm` exposed from the host.
- **Non-interactive CLI**: `incus launch` and `incus init` read configuration from `stdin` when not attached to a terminal; redirect `</dev/null` in scripts.
- **Supported OS**: Debian and Ubuntu releases served by Zabbly (`bookworm`, `trixie`, `jammy`, `noble`, `resolute`) on `amd64` and `arm64`.


---

_Note: This file was auto-generated from the [devcontainer-feature.json](https://github.com/minato-ryan/devcontainer-features/blob/main/src/incus/devcontainer-feature.json).  Add additional notes to a `NOTES.md`._
