# Golden Path Lab

A local Mattermost HA cluster installed the way we tell customers to install it:
app nodes are amd64 AlmaLinux 9 systemd containers that the Parthenon installer
sets up from the official tarball, with Postgres, nginx, Prometheus, Grafana and
Loki alongside.

## Host notes

App nodes are amd64 on every host, so on Apple Silicon they run under emulation.

| Host | systemd boots (private cgroup namespace) | Shared `./data` bind mount | Notes |
|---|---|---|---|
| OrbStack (macOS, Rosetta) | yes, `running` in about 2 s | yes | Best effort. OrbStack ignores `chown` on bind mounts: every file shows as `root:root` mode 0666, but UID 2000 on any node can read, write and delete. |
| Docker Desktop for Mac, Rosetta | not run yet | not run yet | |
| Docker Desktop for Mac, QEMU | not run yet | not run yet | |
| Linux, Docker Engine, cgroup v2 | not run yet | not run yet | |

chronyd's seccomp filter fails when an amd64 node runs emulated on an arm64
kernel, so the node image turns it off.
