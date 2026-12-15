---
title: Golden Path Lab Foundation - Plan
type: feat
date: 2026-11-26
topic: golden-path-foundation
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
deepened: 2026-11-26
---

# Golden Path Lab Foundation - Plan

## Goal Capsule

- **Objective:** A Mattermost engineer can start, on their own laptop, a multi-node Mattermost cluster installed the way we tell customers to install it, and watch it through the observability stack we recommend, without setting anything up by hand. This plan covers only the foundation; SSO, read replicas, search, Calls and the other extras are not active scope.
- **Means:** App nodes are systemd containers that the Parthenon installer sets up from the official tarball. Every other service is a stock container. A `lab` shell command drives the lifecycle (KTD1, KTD2).
- **Product authority:** The repo owner, who is also the lab's first user. Product behavior is owned by the Requirements below; implementation mechanism by the Key Technical Decisions.
- **Open blockers:** Config-in-database (R8) needs a new mode in Parthenon, and the Parthenon maintainer has to agree to it. This blocks finishing R8 (AE3), not starting the work: the lab runs from the Parthenon PR branch until it merges (KTD3).
- **Execution profile:** Two deliveries. PR1 is a pull request to Parthenon (`mm-tomreeve/implement`, public, the owner has write access). PR2 is the lab itself, committed straight to `master` in this repo. Units U1–U2 belong to PR1, U3–U9 to PR2.
- **Stop conditions:** Stop and return to the repo owner if (a) an amd64 AlmaLinux 9 systemd container cannot boot on Docker Desktop for Apple Silicon under either Rosetta or QEMU (U3), (b) neither a host bind mount nor a named volume gives every node a writable shared data directory (U3), or (c) the Parthenon maintainer rejects the config-in-database mode.
- **Who finishes:** `ce-work` or the repo owner implements; the repo owner opens PR1 and commits PR2. AE2 on macOS needs a Mac running Docker Desktop, which the owner's laptop (OrbStack) is not.

---

## Product Contract

### Summary

A one-command local lab for macOS Apple Silicon and Linux x86_64. Parthenon installs Mattermost from the official tarball into amd64 systemd containers that form an HA cluster, with config in the database and a shared host directory for files. Stock containers run Postgres, the nginx load balancer, Prometheus, Grafana and Loki with the published dashboards loaded, and a light steady load keeps the dashboards live.

The implementation is a `lab` shell script with start, stop, reset and status commands and a gitignored settings file. Two small Parthenon changes go upstream. An end-to-end check script runs the acceptance examples against a real lab.

### Problem Frame

Nobody at Mattermost can quickly stand up a multi-node Mattermost installed the documented Linux way (tarball plus systemd) with the monitoring we recommend. So neither the install path nor the monitoring guidance gets exercised internally.

The closest existing tool, CS-Repro-Mattermost, runs Mattermost from the Docker image, configures it through `MM_*` environment variables, and mounts one shared config and data folder into every node. It hides real HA requirements and did not work reliably on Linux hosts. Apart from that, the team does not test this setup at all.

The lab is an internal technical evaluation environment. It is not a customer demo and customers will not run it.

### Key Decisions

- **Internal evaluation environment, not a customer demo.** The lab favors settings, fidelity and quick resets over guided demo polish. (session-settled: user-directed — chosen over a customer-facing demo environment: the audience is internal engineers.)
- **App nodes are systemd containers installed the golden-path way.** Containers give the tarball layout, the systemd unit, the documented log location and the tarball upgrade steps without real VMs. Governs R5, R6. (session-settled: user-directed — chosen over running Mattermost from the Docker image: the lab must exercise how we deploy on non-Kubernetes Linux.)
- **Parthenon is the installer.** The lab wraps Parthenon instead of shipping its own Ansible, so every fresh start also exercises the installer we hand customers. Lab needs that fit a production installer go upstream to Parthenon; the rest stay in the lab. Governs R6, R8, R15, R16. (session-settled: user-directed — chosen over contributing a lab mode to Parthenon and over writing an independent docs-faithful installer: no duplicate installers.)
- **Only app nodes are golden-path machines.** Postgres and nginx run as stock containers, so their signals come from container logs and sidecar exporters rather than the docs' per-server collectors. Governs R11, R12, R17, R18. (session-settled: user-directed — chosen over also making Postgres and nginx machines, and over making every server a machine: keep the lab small.)
- **amd64 app nodes on every host.** Macs run them under emulation and get the same tarball and prepackaged plugins as customers; the arm64 tarball ships without them. Governs R5. (session-settled: user-directed — chosen over native arm64 on Macs and over a per-run switch: match customer servers.)
- **Config lives in the database.** With per-node `config.json`, the HA docs make the System Console read-only. Governs R8. (session-settled: user-directed — chosen over accepting a read-only console and over a lab-side migration after install: config-in-DB is the docs' recommended HA setup and fits Parthenon.)
- **Files live in a shared host directory with the local file driver.** This matches customers running NFS underneath; real NFS is too heavy for the lab. Governs R9. (session-settled: user-directed — chosen over S3 on a MinIO container: most bare-metal customers use NFS.) Conflict call-out: Docker Desktop for Mac has open ownership bugs on bind mounts for non-root users (docker/for-mac#6243). U3 proves the bind mount first; if it fails, KTD7's named-volume fallback applies, which the repo owner accepted during planning.
- **Observability is the core of the foundation, and alerting waits.** node_exporter is included although the docs mention it only for Calls. Governs R14–R20. (session-settled: user-directed — chosen over adding alerting now and over leaving out exporters the docs don't name: the observability stack is what this foundation exists to show.)
- **Published dashboards only.** Mattermost, the exporters and the docs already publish dashboards, so the lab builds none of its own. Governs R19.
- **Steady light load from startup.** Without traffic, request, latency and websocket panels stay flat. Governs R21. (session-settled: user-directed — chosen over on-demand load and over no load: dashboards must show real data right away.)
- **Bring your own license.** Cluster mode and metrics need an Enterprise license, and none is shipped with the repo. Governs R3. (session-settled: user-directed — chosen over a trial license.)
- **Supported hosts are macOS Apple Silicon and Linux x86_64.** Governs R1. (session-settled: user-directed — chosen over also supporting Linux arm64 and Windows/WSL2.)
- **Install on every fresh start.** Each fresh start runs Parthenon on every node, with downloads cached. A prebuilt node image is the fallback if startup under emulation proves too slow. Governs R6.

<!-- ce-section: work-relationships -->
### How This Work Fits Together

This plan covers the foundation: app nodes, Postgres, load balancer, shared files and the observability stack. The breakdown below is the current understanding, not a committed roadmap.

- **SSO (LDAP, SAML, OpenID):** Depends on this foundation, especially editable config (R8). Can reuse the CS-Repro-Mattermost LDAP directory and LDIF files and a Keycloak realm that federates that directory. CS-Repro's realm is for Keycloak 18, which it has an open issue to upgrade (CS-Repro #14), so start from a current Keycloak and don't copy the realm as is. Its sample data also lacked LDAP-synced groups at first (CS-Repro #4); include them from the start so group sync can be tested.
- **Postgres read replicas:** Depends on the Postgres container (R11). Don't copy CS-Repro-Mattermost's replica init script: it starts a normal database, wipes it, then copies the primary, and its author considers it a hack (CS-Repro #11). Each replica should start as a replica from an empty data directory.
- **Search and Calls:** Depend on this foundation. Parthenon already has OpenSearch and rtcd roles; still to decide whether those run as machines or as stock containers. In CS-Repro, a freshly configured Elasticsearch did not index until someone pressed "Test connection" in the System Console and then purged and reindexed (CS-Repro #10). Seeding should do the equivalent itself. For Calls, import the published Calls performance dashboard with its datasource variable pointed at the lab's Prometheus (CS-Repro #17). The Calls recorder starts containers of its own and needs a Docker socket, which CS-Repro hasn't solved (#15).
- **Extras (alerting, rolling upgrades, failure scenarios, mitmproxy egress inspection, personal access tokens with a ready-made token for `sysadmin` (CS-Repro #16), mattermost-plugin-metrics (CS-Repro #13)):** Depend on this foundation. Can proceed independently of each other.
- **Parthenon config-in-database mode:** Enables R8. Lives in the Parthenon repo and needs its maintainer's agreement. Planned here as U1.

### Requirements

**Startup and hosts**

- R1. One command brings up the full foundation from a fresh clone, both on macOS Apple Silicon with Docker Desktop and on Linux x86_64 with native Docker Engine.
- R2. Docker with Compose is the only host prerequisite.
- R3. The lab refuses to start when no license file is in the gitignored license folder, and says where to put it.
- R4. Lab commands stop the lab, start it again with data kept, and reset it to a fresh state.

**Golden-path app nodes**

- R5. Each app node is an amd64 Linux container running systemd, on both supported hosts.
- R6. Parthenon installs Mattermost on each app node from the official tarball, without prompts, whenever the lab starts fresh.
- R7. The number of app nodes is a setting with a default of 2, and all app nodes join one HA cluster.
- R8. Mattermost config is stored in the Postgres database, so System Console changes apply to every node.
- R9. All app nodes use one shared host directory as Mattermost's data directory, with the local file driver, and every node can read and write it on both supported hosts.
- R10. The Mattermost version is a setting.

**Supporting services**

- R11. Postgres runs as a stock container and is the single database for Mattermost.
- R12. nginx runs as a stock container and balances HTTP and websocket traffic across all app nodes; users reach Mattermost through it.
- R13. Prometheus, Grafana and Loki run as stock containers.

**Observability**

- R14. Prometheus scrapes Mattermost's metrics endpoint on every app node.
- R15. Parthenon installs node_exporter on every app node, and Prometheus scrapes it.
- R16. Parthenon installs an OpenTelemetry Collector on every app node that ships Mattermost's logs to Loki.
- R17. Postgres metrics reach Prometheus through an exporter, and Postgres logs reach Loki.
- R18. nginx metrics and logs reach Prometheus and Loki, showing traffic and errors per app node.
- R19. Grafana starts with Prometheus and Loki data sources and only published dashboards loaded: the Mattermost dashboards from grafana.com and the docs, the standard Node Exporter dashboard, the docs' Loki logs dashboard, and standard Postgres and nginx exporter dashboards.
- R20. Every metric and log line says which app node or service it came from.

**Traffic**

- R21. Once startup finishes, the lab seeds sample data and runs a light, steady load against Mattermost through nginx until the lab stops.

### Key Flows

- F1. First start
  - **Trigger:** An engineer has cloned the repo and put a license file in the license folder.
  - **Steps:** The engineer runs the start command. The lab checks for the license, starts the stock containers, starts the app-node containers, runs Parthenon on each node, waits for every node to answer, seeds sample data, confirms that all nodes joined the cluster, and starts the load. It then prints the URLs and logins for Mattermost and Grafana.
  - **Outcome:** Mattermost is reachable through nginx and Grafana shows live data.
  - **Covered by:** R1, R3, R6, R7, R19, R21

### Acceptance Examples

- AE1. **Covers R3.** Given a fresh clone with no license file, when the engineer runs the start command, then no containers start and the message names the license folder.
- AE2. **Covers R1, R14–R21.** Given a fresh clone with a license on either supported host, when startup finishes, then Grafana shows a Mattermost dashboard with request traffic from both app nodes, the Node Exporter dashboard lists each app node, and Loki shows recent Mattermost logs from each app node.
- AE3. **Covers R8.** Given a running 2-node cluster, when the engineer changes a setting in the System Console, then the System Console is not read-only and both nodes report the new value.
- AE4. **Covers R9.** Given a running 2-node cluster, when a file is uploaded through one node, then it downloads correctly when the request is served by the other node.
- AE5. **Covers R7.** Given the app-node setting is 3, when the lab starts fresh, then all 3 nodes join the cluster and appear in the dashboards.

### Success Criteria

- AE2 passes on both macOS Apple Silicon and Linux x86_64 before the foundation counts as done.
- A first start with empty caches finishes within 15 minutes, and a start after `reset` with warm caches within 10 minutes, on an M-series Mac under Rosetta. Past either threshold, the prebuilt-image fallback becomes the next piece of work.

### Scope Boundaries

**Deferred for later (planned next)**

- Postgres read replicas
- SSO: LDAP, SAML and OpenID
- Search (OpenSearch or Elasticsearch)
- Calls and rtcd

**Out of scope for now**

- Alerting rules and alert routing
- Rolling upgrades and upgrade scenarios
- mitmproxy egress inspection
- S3 or MinIO file storage, and a real NFS server
- Running Postgres, nginx or the monitoring stack as golden-path machines
- Real VMs or cloud targets
- Linux arm64 and Windows/WSL2 hosts
- Customer-facing demo polish, such as a landing page or guided scenarios

**Considered and not built**

- Stopping chronyd from adjusting the host clock. Parthenon always starts chronyd, and in a privileged container on a Linux host it can slew the host clock. It slews toward NTP time, the same target as the host's own daemon, so no harm was traced. Revisit if a Linux user reports clock jumps.
- Disk-space preflight. A full Docker disk fails loudly during image pulls or tarball extraction. Revisit if users hit it mid-install.
- A lab-wide lock against two `lab` commands running at once. The engineer who typed both sees the overlap immediately, and U6 already refuses to start a second installer inside a node, which is the only step where overlap could corrupt state. Revisit if overlapping runs cause damage that goes unnoticed.
- Running two labs side by side on one host. The Compose project name, subnet and ports are fixed per checkout. Revisit if engineers need parallel labs.
- Real per-node CPU and memory accounting (cAdvisor). node_exporter inside each node reports the whole Docker VM, so nodes look alike on the Node Exporter dashboard. The dashboard still lists every node, which is what R15 and AE2 ask. Revisit if engineers need per-container resource views.
- OrbStack as a Mac target. It is likely to work but is best effort; only Docker Desktop is validated.

#### Deferred to Follow-Up Work

- A Parthenon "HA app servers" setting that writes `ClusterSettings` and drops the always-on "Single application server" report risk (`roles/report/templates/risks.yml.j2:40-42`). Until then the lab uses `mattermost_config_overrides` (KTD4).
- The prebuilt node image, if the Success Criteria startup thresholds are missed.
- CI for this repo. There is no remote yet, and the end-to-end check needs a license.

### Dependencies / Assumptions

- **Parthenon maintainer agreement:** R8 depends on the maintainer accepting the config-in-database mode (U1).
- **Unverified assumption:** an amd64 AlmaLinux 9 systemd container boots under emulation on Docker Desktop for Apple Silicon. Parthenon's own container tests ran arm64 on Apple Silicon, and no amd64-under-emulation run exists. U3 proves this first. AlmaLinux 9 ships systemd 252, below the systemd 258 line that one unverified report says breaks under Rosetta.
- **Confirmed (`deploy_components`):** Parthenon can install Mattermost alone on a server, against a remote database, through `deploy_components`. It adds node_exporter when `deploy_monitoring_exporters` is true. It adds the OpenTelemetry Collector when `deploy_log_shipping` is true and `logging_loki_url` is set.
- **Confirmed (non-interactive install):** Parthenon runs without prompts via `install.sh --answers <file> --non-interactive`.
- **Confirmed (shared storage):** HA requires every node to see the same file storage with matching ownership.
- **Confirmed (execution model):** Parthenon runs Ansible locally on each node (`inventory/localhost.yml`), so the lab runs `install.sh` inside every node, as Parthenon's `tests/e2e/run.sh` does. Parthenon accepts only RHEL-family 9 or 10 (`install.sh:213-229`).
- **Confirmed (no HA support):** Parthenon writes no `ClusterSettings` (KTD4).
- **Network:** the lab needs internet access on first start to download tarballs, images, Parthenon and load-test-ng sources.

### Outstanding Questions

**Gates on finishing**

- Will the Parthenon maintainer merge U1 and U2? Until then the lab pins the PR branch commit (KTD3). R8 and AE3 count as done only once the pin points at a merged commit.

**Deferred to implementation**

- Whether the private cgroup namespace or Parthenon's host-cgroup recipe boots reliably on every host (KTD5). U3 decides.
- Whether the bind-mounted host directory works for the `mattermost` user on Docker Desktop (KTD7). U3 decides.
- How the log collector turns the nginx upstream node name into a Loki index label (KTD10).
- Whether load-test-ng's websocket client trips Mattermost's origin check when SiteURL is `http://localhost:<port>` and the load connects to `http://nginx`.

### Sources / Research

- Parthenon installer: https://github.com/mm-tomreeve/implement
  - `roles/mattermost/templates/mattermost.service.j2:21` (config.json via `MM_CONFIG`)
  - `roles/common/tasks/selection.yml:12-47` (component selection)
  - `tests/e2e/run.sh:13,47-74` (systemd containers wired by answer files)
  - `tests/e2e/answers/common.yml` (container-friendly answers)
  - `roles/mattermost/tasks/main.yml:2-14,46-53,165-245` (user, data dir, config merge)
  - `roles/mattermost/tasks/verify.yml:25-30` (SiteURL check reads config.json)
  - `roles/common/filter_plugins/answers.py:17-48` (strict answer keys)
  - `roles/loki/templates/config.yml.j2:43-48` (OTLP index labels)
  - `roles/prometheus/templates/prometheus.yml.j2` (job names, `instance` labels)
  - `roles/report/templates/risks.yml.j2:12-13` (arm64 tarball without plugins)
- CS-Repro-Mattermost: https://github.com/coltoneshaw/CS-Repro-Mattermost — LDAP LDIF files and a Keycloak realm to reuse in later plans. Its open issues (#10, #11, #13–#17, as of 2026-12-15) record known problems; the follow-on notes above take them into account.
- Mattermost docs (`mattermost/docs` repo, `source/`):
  - `administration-guide/scale/high-availability-cluster-based-deployment.rst:34,214-220,399-404` (shared storage, `ReadOnlyConfig`)
  - `administration-guide/configure/configuration-in-your-database.rst`
  - `administration-guide/scale/deploy-prometheus-grafana-for-performance-monitoring.rst:61-118` (port 8067, license, dashboard IDs)
  - `administration-guide/scale/deploy-grafana-loki-for-centralized-logging.rst`, `samples/loki/`, and `samples/grafana-dashboards/`
- Mattermost server (`mattermost/mattermost` repo, `server/`):
  - `cmd/mattermost/commands/db.go:30-46` (`db init` with `MM_CUSTOM_DEFAULTS_PATH`)
  - `config/store.go:272-282` (custom defaults apply only to an empty store)
  - `channels/app/server.go:1111-1114` (cluster starts once, at server start, only with a Cluster license)
  - `channels/api4/cluster.go:15-22` (`/api/v4/cluster/status` needs a session)
  - `cmd/mmctl/commands/sampledata.go` (`mmctl sampledata`, credentials in `sampledata_util.go:115-142`)
  - `build/docker/` (reference Prometheus, Grafana, Loki and OTel Collector configs)
- External:
  - Docker Desktop bind-mount ownership: https://github.com/docker/for-mac/issues/6243
  - cgroup v2 and systemd containers: https://github.com/moby/moby/issues/42275, https://github.com/kubernetes-sigs/kind/pull/2709
  - OTel `loki` exporter removal; use OTLP: https://grafana.com/docs/loki/latest/send-data/otel/native_otlp_vs_loki_exporter/
  - Promtail end of life: https://grafana.com/docs/loki/latest/send-data/promtail/
  - load-test-ng local use: https://github.com/mattermost/mattermost-load-test-ng/blob/master/docs/local_loadtest.md

**Product Contract preservation:** restructured, no scope change.
- F1's steps now say "waits for every node to answer … confirms that all nodes joined the cluster" in place of "waits for the cluster to be healthy". The cluster-status API needs the admin login that seeding creates (KTD11).
- The planning-deferred questions are resolved in KTD5–KTD12, and the start-time threshold moved into Success Criteria.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **The `lab` command is a bash script written for bash 3.2 that needs no host tools besides Docker.** It runs on stock macOS and Linux shells. Anything that needs a parser runs inside a container: JSON checks use `python3` inside node 1, and downloads use a throwaway container. This keeps R2 true without a Go toolchain or `jq` on the host. A Go CLI was rejected because it would add a build step or a prebuilt binary for little gain over a few hundred lines of shell.
- KTD2. **The fixed stack lives in `compose.yaml`; per-node pieces are generated into `.lab/`.** From the node count, `lab` writes three files: a Compose file with one service per app node on a static IP, Prometheus `file_sd` targets, and the nginx upstream plus an IP-to-node-name map. A Compose service is named `mm-app-N` and its hostname is the same, so `instance`, `host.name` and `service.instance.id` all carry the node name (R20). Static IPs were chosen over DNS because nginx resolves upstreams once at start, and because `$upstream_addr` is an IP that needs mapping to a name.
- KTD3. **Parthenon comes from a pinned commit, copied into each node at install time.** `lab.env` holds `PARTHENON_REPO` and `PARTHENON_REF`. `lab` downloads that commit's GitHub archive into `.cache/parthenon/<ref>/`, or uses `PARTHENON_DIR` when it points at a local checkout. The lab copies Parthenon into the node at install time instead of baking it into the image. Baking would mean a pin change rebuilds the image, which recreates node containers and silently loses their installs. Until U1 merges, the default ref is the U1 branch commit.
- KTD4. **Clustering is turned on through Parthenon's existing `mattermost_config_overrides`.** The lab's answer file sets `ClusterSettings.Enable` and `ClusterName`. `UseIPAddress` and `GossipPort` keep their defaults, because each node has exactly one NIC and Mattermost advertises its IP. The same override sets what the load needs: `TeamSettings.EnableOpenServer`, `EnableUserCreation`, `MaxUsersPerTeam`, and `RateLimitSettings.Enable: false`. Overrides were chosen over waiting for an upstream HA setting because the override key already exists and is a supported customer path. The upstream setting is follow-up work.
- KTD5. **The node image is `almalinux/9-init`, linux/amd64, pinned by digest, with prerequisites baked in.** Parthenon rejects anything but RHEL-family 9 or 10. EL10 needs x86-64-v3, which is riskier under emulation. The image pre-installs:
  - Parthenon's `PREREQ_PACKAGES` and `common_packages`
  - the `ansible.posix` collection, copied into Parthenon's `collections/` at install time
  - a `mattermost` user and group with fixed UID/GID 2000 (Parthenon's `user` task keeps an existing UID)
  - the mount point for the shared data directory
  
  Container flags: privileged, private cgroup namespace, tmpfs on `/run`, `/run/lock` and `/tmp`, `stop_signal: SIGRTMIN+3`. Parthenon's proven `cgroup: host` plus `/sys/fs/cgroup` bind mount is the fallback if U3 shows the private namespace fails on a host. Privileged mode is needed anyway, because Parthenon's otelcol unit needs `CAP_DAC_READ_SEARCH` and its exporters use `ProtectSystem=strict`.
- KTD6. **Install order: node 1 alone, then nodes 2..N in parallel, each recorded by a marker inside the container.** Node 1 runs schema migrations and seeds the database config (U1's `db init`). Starting nodes together against an empty config store races on a unique constraint. A node counts as installed only when `/var/lib/golden-path/installed` exists inside it, written after `install.sh` exits 0. A recreated container has no marker and is reinstalled (R6). A failed or interrupted node is retried on the next start. App nodes are started with `--no-recreate`, so a changed definition never silently discards an install.
- KTD7. **The shared data directory is `./data` bind-mounted at `/var/opt/mattermost/data` on every node (R9).** Before any install, a probe writes a file as UID 2000 on each node, reads and deletes it from every other node, and checks that root can chown. If U3 finds the bind mount unusable on Docker Desktop, the default switches to a named volume shared by all nodes. It is still one shared directory with the local driver, just not browsable from the host. Only one of the two ships, not a toggle.
- KTD8. **Settings live in a gitignored `lab.env`, and the values a lab was created with are recorded in `.lab/state.env`.** The recorded values are the Mattermost version, subnet and ports. On `start`, a change to any of them refuses with "run `./lab reset` first". A changed node count is applied: new nodes are created and installed, removed nodes are dropped from Compose, the nginx and Prometheus files are regenerated, and nginx is reloaded, because it reads its upstreams only at start or reload. Host ports default off the Mattermost dev environment's: Mattermost 18065, Grafana 13000, Prometheus 19090. All are bound to `127.0.0.1`.
- KTD9. **Prometheus uses `file_sd` targets with `instance` set to the node name, and keeps Parthenon's job names.** The jobs are `mattermost` (:8067), `node` (:9100), `otelcol` (:8888), `postgres`, `nginx`, `loki`, `grafana` and `prometheus`. `file_sd` was chosen over Docker discovery, which needs the Docker socket inside Prometheus, and over DNS discovery, which yields IPs instead of names. The `postgres` job adds static `kubernetes_namespace` and `release` labels so dashboard 9628's variables resolve.
- KTD10. **Postgres and nginx logs reach Loki through one stock `otel/opentelemetry-collector-contrib` container that tails log files, with no Docker socket.**
  - Postgres runs with `logging_collector=on` and `log_destination=jsonlog`, writing under its data volume. The collector mounts that volume read-only and runs as root.
  - nginx writes a JSON access log with `$upstream_addr`, `$upstream_status`, the mapped node name and timings to `access.json.log` on a `nginx-logs` volume. That filename avoids the stock image's stdout symlinks.
  - Both are exported with `otlphttp` to Loki's `/otlp` endpoint, with `service.name` set to `postgres` or `nginx`.
  
  Loki's config follows Parthenon's `roles/loki/templates/config.yml.j2`, extended so `service.instance.id` and the nginx upstream node are index labels. The app nodes' own collectors come from Parthenon (R16). Promtail (end of life) and the Loki Docker driver (a host plugin) were ruled out.
- KTD11. **Seeding uses `mmctl --local sampledata -g 0` on node 1; health uses `/api/v4/cluster/status` logged in as the seeded `sysadmin`.** `mattermost sampledata` no longer exists. Seeding is skipped when `sysadmin` already exists, which is a database check rather than a host marker that could outlive the database. The cluster check passes when it sees exactly N entries, each with a non-empty `version`, all sharing one `config_hash`. It runs as a Python script inside node 1.
- KTD12. **Load comes from mattermost-load-test-ng `ltagent`, built from a pinned tag in a multi-stage Dockerfile.** It runs SimulController with 10 users, `Rate 1.0`, `MaxActiveUsers 50`, `EnabledPlugins []`, against `http://nginx` as `sysadmin`. It runs natively on both hosts because it is built for the host's architecture. There is no published image, and the release binaries are amd64-only. It shares credentials with sampledata out of the box.
- KTD13. **Dashboards are fetched once by a maintainer script, pinned by revision, and committed with datasource references rewritten.** `scripts/fetch-dashboards.sh` downloads the set below and rewrites `${DS_PROMETHEUS}`, `${DS_MATTERMOST}` and `${DS_LOKI}` to the fixed datasource UIDs `prometheus` and `loki`. File provisioning does not resolve `__inputs`, and committing the files removes a startup network dependency. The set (R19):
  - Mattermost from grafana.com: 15582, 15581, 2539, 2545, 21305, 21460, 22736, 21695
  - Mattermost from the docs' `samples/grafana-dashboards/`, including `mattermost-loki-logs.json`, minus duplicates of the above
  - Node Exporter Full: 1860
  - PostgreSQL: 9628
  - NGINX exporter: 12708
  - NGINX JSON logs in Loki: 12559
- KTD14. **Parthenon's config-in-database mode is opt-in through a new `mattermost_config_store: file|database` answer key, default `file`.**
  - **Unit:** the database setting puts `MM_CONFIG=<dsn>` in a root-only 0600 `EnvironmentFile`, not inline in the 0644 unit.
  - **Seeding:** the role renders the merged settings it owns today into a custom-defaults JSON and runs `mattermost db init` before the first start. On an empty store this seeds the config. On an existing store it only runs migrations, so a second node or a re-run is safe.
  - **Re-runs:** they apply the owned settings with `mmctl --local config patch` after start.
  - **Verify and upgrade:** they read config through `mmctl --local` instead of `config.json`.
  
  `mmctl config migrate` was rejected because it needs a running server in local mode.

### High-Level Technical Design

Component topology (R5, R11–R18):

```mermaid
flowchart TB
  user[Engineer browser] -->|127.0.0.1:18065| nginx
  user -->|127.0.0.1:13000| grafana
  load[load-test-ng] --> nginx
  nginx --> app1[mm-app-1 systemd: Mattermost, node_exporter, otelcol]
  nginx --> app2[mm-app-N ...]
  app1 --> pg[(Postgres: data + config)]
  app2 --> pg
  app1 --- shared[(shared data dir)]
  app2 --- shared
  app1 -->|OTLP logs| loki
  app2 -->|OTLP logs| loki
  logcol[log collector] -->|tails pg + nginx logs| loki
  prom[Prometheus] -->|file_sd| app1
  prom --> app2
  prom --> pgexp[postgres-exporter] --> pg
  prom --> nginxexp[nginx-exporter] --> nginx
  grafana --> prom
  grafana --> loki
```

Start sequence (F1, KTD6, KTD11):

```mermaid
sequenceDiagram
  participant L as lab start
  participant D as Docker Compose
  participant N1 as mm-app-1
  participant Nx as mm-app-2..N
  L->>L: preflight (license, Docker, amd64, ports, settings vs state)
  L->>L: render .lab/ files, fetch Parthenon ref
  L->>D: up stock services, up app nodes (--no-recreate)
  L->>N1: wait for systemd, shared-dir probe on all nodes
  L->>N1: install.sh (db init seeds config, migrations), mark installed
  par
    L->>Nx: install.sh, mark installed
  end
  L->>N1: ping every node via its IP
  L->>N1: mmctl --local sampledata (skip if sysadmin exists)
  L->>N1: cluster status check (N nodes, one config_hash)
  L->>D: up load generator
  L->>L: print URLs, logins, phase timings
```

Lab lifecycle (R4, KTD6, KTD8):

```mermaid
stateDiagram-v2
  [*] --> Absent
  Absent --> Running: start (create, install all nodes)
  Running --> Stopped: stop (containers kept)
  Stopped --> Running: start (no install; new or unmarked nodes only)
  Running --> Running: start with changed node count (add or remove nodes)
  Running --> Absent: reset (down -v, clear data dir, clear state)
  Stopped --> Absent: reset
  Running --> Refused: start with changed version, subnet or ports
  Refused --> Absent: reset
```

### Output Structure

```text
lab                                  # entry point (start | stop | reset | status)
lab.env.example
compose.yaml                         # stock services
lib/                                 # sourced by lab: settings, preflight, render, nodes, install, seed
images/node/Dockerfile               # almalinux/9-init amd64 + prereqs + fixed UIDs
images/loadtest/Dockerfile           # load-test-ng built from source
config/parthenon/answers.yml.tmpl
config/postgres/initdb/01-monitoring.sql
config/nginx/nginx.conf
config/prometheus/prometheus.yml
config/loki/loki.yaml
config/otel/collector.yaml
config/loadtest/                     # ltagent and SimulController config
config/grafana/provisioning/{datasources,dashboards}/
config/grafana/dashboards/{mattermost,node,postgres,nginx}/*.json
scripts/fetch-dashboards.sh
tests/lab_test.sh                    # no-Docker tests of preflight and rendering
tests/e2e.sh                         # full-lab acceptance checks
lib/cluster_status.py                # copied into node 1 and run there
README.md
.gitignore                           # lab.env, license/*, data/, .lab/, .cache/
```

### Risks

| Risk | Decision |
|---|---|
| Apple supports general-purpose Rosetta only through macOS 27. Linux-container emulation after that is unannounced. | Accepted. QEMU stays a documented fallback (U3 measures it). If amd64 emulation goes away, the amd64-everywhere Key Decision goes back to the repo owner. |
| systemd 258+ reportedly fails as PID 1 under Rosetta (one unverified report). | Mitigated: the base image is pinned to AlmaLinux 9 (systemd 252) by digest (KTD5). Do not float to EL10 without re-running U3. |
| The Mattermost tarball is about 0.9 GB for v12.x, and an emulated first start may exceed the start wait. | Mitigated: one shared artifact cache (U6), node 1 installs first, start wait raised to 600 s (U2). Startup thresholds are in Success Criteria. |
| The Parthenon maintainer declines U1. | Stop condition (c). The lab keeps working from the branch pin while the repo owner decides. |
| Version drift between the pinned Postgres major, Mattermost version and dashboards. | Mitigated: everything is pinned. U9's run records which versions passed. Pick the Postgres major from the Mattermost version's supported range in the docs requirements page. |

### Implementation Constraints

- Shell is bash 3.2 compatible: no associative arrays, no `mapfile`, no `${var,,}`. All scripts pass `shellcheck`.
- The host needs nothing beyond Docker with Compose v2 and a POSIX shell environment (R2).
- Every image is pinned by tag and digest. Parthenon, load-test-ng and the dashboards are pinned by commit, tag or revision.
- Secrets in `lab.env` are lab-local defaults (database password). The license never leaves `license/`, which is mounted read-only into nodes.

---

## Implementation Units

### PR1: Parthenon config-in-database mode and start wait (mm-tomreeve/implement)

Paths in this group are relative to the Parthenon repo.

### U1. Config-in-database mode

- **Goal:** Parthenon can store Mattermost config in Postgres, so a multi-node install has an editable System Console.
- **Requirements:** R8 (via its Key Decision), KTD14.
- **Dependencies:** none.
- **Files:**
  - `inventory/group_vars/all/defaults.yml`, `answers.example.yml` (new `mattermost_config_store` key)
  - `roles/mattermost/templates/mattermost.service.j2`
  - `roles/mattermost/templates/mattermost.env.j2` (new)
  - `roles/mattermost/tasks/main.yml` (config merge, `db init` seeding, `config patch` on re-run, upgrade backup)
  - `roles/mattermost/tasks/verify.yml` (SiteURL check)
  - `tests/render/scenarios/` (new DB-mode app-server scenario)
  - `tests/test_answers.py`
  - `README.md` (document the mode and "install the first app server before the others")
- **Approach:**
  1. Add the key with validation (`file` or `database`) and keep `file` behavior byte-identical.
  2. In database mode, write the env file (0600, root) holding `MM_CONFIG` and point the unit at it with `EnvironmentFile=`.
  3. Render the merged owned settings to a custom-defaults JSON and run `mattermost db init` as the `mattermost` user before the first start.
  4. After start, apply owned settings with `mmctl --local config patch` so re-runs keep enforcing them.
  5. Switch the SiteURL verify check and the upgrade "keep a copy of config.json" step to `mmctl --local config get` and `config show`.
- **Patterns to follow:** the existing config merge in `roles/mattermost/tasks/main.yml:165-245`; the env-file pattern documented in the Mattermost docs `configuration-in-your-database.rst:44-48,109`.
- **Test scenarios:**
  - The render scenario with `mattermost_config_store: database` produces a unit with `EnvironmentFile=` and no inline `MM_CONFIG`, and an env file with mode 0600.
  - The render scenario with the default (`file`) produces output identical to today's.
  - The answer validator accepts `database` and `file` and rejects `db`.
  - E2E (`make e2e` with app01 switched to database mode): the install succeeds, `SELECT count(*) FROM Configurations WHERE Active` returns 1, and SiteURL verify passes.
  - E2E re-run: a second `install.sh` run on app01 changes nothing and passes verify.
  - E2E: changing `mattermost_site_url` in answers and re-running updates SiteURL in the database config.
- **Verification:** `make lint`, `make test` and `make render` pass. An e2e run in database mode leaves exactly one active config row, and verify reports no critical failures.

### U2. Configurable Mattermost start wait

- **Goal:** Slow hosts (emulated amd64, first start with migrations) can raise the 60-second start wait from the answer file.
- **Requirements:** R6.
- **Dependencies:** none.
- **Files:** `inventory/group_vars/all/defaults.yml`, `answers.example.yml`, `roles/mattermost/defaults/main.yml`, `tests/test_repo_consistency.py` (if it enumerates keys).
- **Approach:** Promote `mattermost_start_wait_seconds` from role defaults to an answer key with the same default of 60 and an integer type check.
- **Test scenarios:**
  - The answer validator accepts `mattermost_start_wait_seconds: 600`.
  - The answer validator rejects a non-integer value.
  - The repo-consistency test still passes with the key present in both the defaults and the example answers.
- **Verification:** `make test` passes, and a render with the key set shows the new wait in the start task.

### PR2: The lab (this repo, committed to master)

Waits on: PR1, merge order only. The lab is built against the PR1 branch commit. R8 and AE3 count as done only once `PARTHENON_REF` points at the merged commit. Separate delivery because PR1 lives in another repository.

### U3. Node image and the two platform spikes

- **Goal:** An amd64 AlmaLinux 9 systemd node boots on every supported host, and every node can write a shared data directory.
- **Requirements:** R5, R9; KTD5, KTD7. Stop condition (a) and (b) in the Goal Capsule.
- **Dependencies:** none.
- **Files:** `images/node/Dockerfile`, `compose.yaml` (node service template shape), `tests/e2e.sh` (spike checks), `.gitignore`, `README.md` (host notes: Rosetta setting, Docker Desktop VMM).
- **Approach:**
  1. Build the image per KTD5 and boot two nodes with the KTD5 flags and the `./data` bind mount.
  2. Check that `systemctl is-system-running` reports `running` or `degraded`, list failed units, and check that `docker stop` finishes within the grace period.
  3. Run the KTD7 shared-directory probe across both nodes.
  4. Run the matrix: Docker Desktop with Rosetta, Docker Desktop with QEMU, Linux Docker Engine with cgroup v2, and OrbStack as best effort.
  5. Record results in `README.md`. Switch to the cgroup or named-volume fallback only if a supported host fails, and apply the switch to every host.
- **Execution note:** Spike first, before any Parthenon or orchestration work. Every later unit rests on these two results.
- **Test scenarios:**
  - On each host in the matrix, two nodes reach `running` or `degraded` within 120 seconds, and no failed units other than a known, harmless list.
  - `docker stop` on a node completes in under 30 seconds.
  - Covers AE4 (partly): a file written as UID 2000 on mm-app-1 is readable and deletable as UID 2000 on mm-app-2.
  - As root, `chown 2000:2000` on a new file in the shared directory succeeds and persists across a container restart.
- **Verification:** The matrix table in `README.md` is filled in, and the chosen cgroup and storage settings work on Docker Desktop (Rosetta) and Linux.

### U4. Stock services stack

- **Goal:** Postgres, nginx, Prometheus, Grafana, Loki, both exporters and the log collector come up preconfigured.
- **Requirements:** R11, R12, R13, R17, R18, R20; KTD9, KTD10.
- **Dependencies:** U3 (network and subnet shape).
- **Files:**
  - `compose.yaml`
  - `config/postgres/initdb/01-monitoring.sql` (monitoring role with `pg_monitor`)
  - `config/nginx/nginx.conf`
  - `config/prometheus/prometheus.yml`
  - `config/loki/loki.yaml`
  - `config/otel/collector.yaml`
  - `config/grafana/provisioning/datasources/datasources.yaml` (UIDs `prometheus`, `loki`)
  - `tests/e2e.sh`
- **Approach:**
  - **Postgres:** stock `postgres:17`, pinned. The database and user come from `POSTGRES_*`. Set `max_connections` to 1024 per the HA docs, plus KTD10's logging flags.
  - **nginx:** the HA docs' upstream, websocket, cache and `max_fails=0` settings, adapted from Parthenon's `roles/nginx/templates/mattermost.conf.j2`. It includes the generated `.lab/nginx/upstreams.conf`. It also has a `stub_status` server for the exporter and raises `client_max_body_size` for uploads.
  - **Prometheus:** the KTD9 jobs reading `.lab/prometheus/targets/*.json`, with `refresh_interval: 30s`.
  - **Loki:** single binary with filesystem storage, per KTD10.
  - **Exporters and collector:** the stock postgres and nginx exporter images, and the log collector per KTD10.
- **Patterns to follow:**
  - Mattermost server `build/docker/` configs.
  - Parthenon `roles/prometheus/templates/prometheus.yml.j2` (job names), `roles/loki/templates/config.yml.j2` and `roles/nginx/templates/mattermost.conf.j2`.
- **Test scenarios:**
  - With the stock stack up and no app nodes, Prometheus reports `up == 1` for the postgres, nginx, loki, grafana and prometheus jobs.
  - Covers R17: after a few queries, Loki returns `{service_name="postgres"}` lines within 2 minutes.
  - Covers R18: a request through nginx produces a `{service_name="nginx"}` JSON line in Loki carrying the upstream node name.
  - Grafana's datasource API lists Prometheus and Loki with UIDs `prometheus` and `loki`, and both health checks pass.
- **Verification:** `docker compose up` of the stock services alone is healthy, and the scenarios above pass from `tests/e2e.sh`.

### U5. `lab` command: settings, preflight, rendering and lifecycle

- **Goal:** One command starts, stops, resets and reports on the lab, refusing unsafe or impossible starts with a clear message.
- **Requirements:** R1, R2, R3, R4, R7, R10; KTD1, KTD2, KTD8.
- **Dependencies:** U3, U4.
- **Files:** `lab`, `lab.env.example`, `lib/settings.sh`, `lib/preflight.sh`, `lib/render.sh`, `lib/lifecycle.sh`, `tests/lab_test.sh`, `.gitignore`.
- **Approach:**
  1. **Settings:** load `lab.env.example` defaults, then `lab.env`. Settings are the node count, Mattermost version, Parthenon repo, ref and dir, ports, subnet and DB password.
  2. **Preflight:** in this order, before any container starts:
     - exactly one license file in `license/` (R3); zero files names the folder, and several files lists them
     - Docker and Compose v2 reachable
     - an amd64 test container runs; on failure, point at the Rosetta and QEMU settings
     - host ports free
     - the subnet is unused by other Docker networks
     - Docker memory of at least 8 GB, as a warning only
     - settings match `.lab/state.env` per KTD8
  3. **Render:** write `.lab/compose.nodes.yml`, `.lab/prometheus/targets/*.json` and `.lab/nginx/upstreams.conf` per KTD2.
  4. **Lifecycle:**
     - `start` runs preflight, render, `compose up` and then hands off to U6 and U7.
     - `stop` runs `compose stop`.
     - `reset` runs `compose down -v --remove-orphans`, clears `data/` through a throwaway container (host users cannot delete UID-2000 files on Linux), and removes `.lab/state.env`. It keeps `.cache/`.
     - `status` shows containers, per-node install markers and URLs.
  5. **Node-count change:** after re-rendering, reload nginx inside its container so the new upstream list takes effect (KTD8). Prometheus picks up the new targets through its `file_sd` refresh.
  6. **Timing:** print the duration of each phase at the end of `start`.
- **Test scenarios:**
  - Covers AE1: with an empty `license/`, `./lab start` exits non-zero, prints a message naming `license/`, and creates no containers (no Docker calls are made before the check).
  - With two license files, `start` refuses and lists both.
  - Rendering with N=3 produces three node services with consecutive static IPs. It also produces three target entries per node job, each with `instance` set to `mm-app-1` through `mm-app-3`, and an nginx upstream with three servers and a matching IP-to-name map.
  - Rendering with N=1 produces a valid single-node file set.
  - A `state.env` recording version X, with `lab.env` set to version Y, makes `start` refuse with a message to run `reset`.
  - A changed node count against an existing `state.env` is accepted.
  - A host port already in use makes preflight fail and name the port and its setting.
- **Verification:** `tests/lab_test.sh` passes without Docker for the preflight and render cases. `shellcheck` is clean.

### U6. Node install orchestration

- **Goal:** Every new or unfinished node gets Mattermost, node_exporter and otelcol from Parthenon, in the right order, with failures visible per node.
- **Requirements:** R6, R7, R8, R9, R10, R14, R15, R16, R20; KTD3, KTD4, KTD6, KTD7.
- **Dependencies:** U1, U2 (on the pinned branch), U3, U5.
- **Files:** `lib/parthenon.sh` (fetch the ref or use `PARTHENON_DIR`), `lib/install.sh`, `config/parthenon/answers.yml.tmpl`, `tests/e2e.sh`.
- **Approach:**
  1. Fetch the Parthenon ref into `.cache/parthenon/<ref>/` with a throwaway container, unless `PARTHENON_DIR` is set.
  2. Render one answer file, identical for every node. Its keys:
     - **Host and network:** `firewall_manage: false`, `selinux_manage: false`, `deploy_internet: yes`, `monitoring_scrape_sources` set to the lab subnet.
     - **Components:** `deploy_components: [mattermost]`, `deploy_monitoring_exporters: true`, `deploy_log_shipping: true`, `logging_loki_url: http://loki:3100`, `deploy_name: golden-path`.
     - **Mattermost:** `mattermost_edition: enterprise`, `mattermost_version_channel: pinned` with the version from `lab.env`, the site URL, the license path under `/lab/license/`, and the local file driver at `/var/opt/mattermost/data`.
     - **Database:** the `postgres` host, `sslmode: disable`, and `mattermost_db_max_open_conns: 100`.
     - **New PR1 keys:** `mattermost_config_store: database` and `mattermost_start_wait_seconds: 600`.
     - **Overrides:** `mattermost_config_overrides` per KTD4.
  3. Wait for systemd on each node, then run the KTD7 probe across all nodes.
  4. For each unmarked node, copy Parthenon and the baked collection in. First check that no `install.sh` is already running in that node. Then run `install.sh --answers … --non-interactive --yes`. Node 1 goes first, the rest in parallel (KTD6).
  5. Send each node's output to `.lab/logs/<node>-install.log`. Print one line per node, plus the last 40 lines of any failed log, and exit non-zero if any node failed.
  6. Bind-mount `.cache/artifacts` at `/var/cache/mattermost-implement` on every node, so the tarball downloads once.
- **Patterns to follow:** Parthenon `tests/e2e/run.sh:55-74` (wait, copy, exec, log capture) and `tests/e2e/answers/common.yml`.
- **Test scenarios:**
  - A fresh start with N=2 installs mm-app-1 before mm-app-2 starts installing. Both get markers, and both answer `/api/v4/system/ping` with 200.
  - `lab stop` then `lab start` runs no installer, and both nodes come back with their data.
  - Simulate an interrupted install by killing the exec after node 1 is marked. The next `start` installs only mm-app-2.
  - With an `install.sh` process already running in a node, `start` does not launch a second one and says so.
  - A forced install failure (wrong DB password in `lab.env`) prints the failing node's name and log tail, exits non-zero, and leaves no marker.
  - Raising the node count from 2 to 3 on a running lab installs only mm-app-3, which joins the cluster. The nginx JSON access log then shows requests served by mm-app-3.
  - `PARTHENON_DIR` pointing at a local checkout is used instead of the pinned ref.
  - Covers AE3: as `sysadmin`, patch `ServiceSettings.EnableDeveloper` through mm-app-1's API. `mmctl --local config get` on mm-app-2 returns the new value, and the config API reports the console as not read-only.
- **Verification:** After a fresh start, `Configurations` holds one active row. Every node runs `mattermost`, `node_exporter` and `otelcol` units, active. `.cache/artifacts` holds exactly one Mattermost tarball.

### U7. Seeding, cluster check and load

- **Goal:** Startup finishes with sample data, a confirmed N-node cluster and steady traffic, then prints how to get in.
- **Requirements:** R7, R21; F1; KTD11, KTD12.
- **Dependencies:** U6.
- **Files:**
  - `lib/seed.sh`
  - `lib/cluster_status.py`
  - `images/loadtest/Dockerfile`
  - `config/loadtest/config.json`, `config/loadtest/simulcontroller.json`
  - `compose.yaml` (load service, started last)
  - `tests/e2e.sh`
- **Approach:**
  1. Ping every node by IP until all answer.
  2. Run sampledata as the `mattermost` user inside mm-app-1, unless `sysadmin` exists.
  3. Run the cluster-status script inside mm-app-1 until it passes or 5 minutes pass.
  4. Start the load service.
  5. Print the Mattermost URL, the `sysadmin` login, the Grafana URL with its login, and the Prometheus URL.
- **Test scenarios:**
  - On a fresh start, `sysadmin` can log in through nginx, and the sample teams exist.
  - A second `start` (after `stop`) does not re-run sampledata, and the post count is unchanged.
  - Covers AE5: with N=3, the cluster check reports three nodes with one `config_hash`, and startup succeeds.
  - With one node's Mattermost stopped by hand, the cluster check times out with a message naming the missing node.
  - Within 2 minutes of startup, `sum by (instance) (rate(mattermost_http_requests_total[1m]))` is above 0 for every node.
  - Websocket traffic appears in `mattermost_websocket_broadcasts_total` or the equivalent websocket metric on at least one node.
- **Verification:** `./lab start` ends by printing logins. The load container stays up and logs no repeated auth or rlimit errors.

### U8. Published dashboards

- **Goal:** Grafana opens with the full published dashboard set, rendering against the lab's data sources.
- **Requirements:** R19, R20; KTD13.
- **Dependencies:** U4 for provisioning; U6 and U7 for the AE2 scenarios, which need running nodes and traffic.
- **Files:** `scripts/fetch-dashboards.sh`, `config/grafana/provisioning/dashboards/dashboards.yaml`, `config/grafana/dashboards/**/*.json`, `tests/e2e.sh`.
- **Approach:**
  1. The fetch script downloads each KTD13 dashboard at a pinned revision. Downloads run in a throwaway container.
  2. It rewrites datasource inputs to the fixed UIDs and drops `__inputs`.
  3. It writes one folder per area.
  4. Provisioning loads the folders with `foldersFromFilesStructure`.
  5. The committed JSON is the runtime source, so the fetch script never runs at start.
- **Test scenarios:**
  - After start, Grafana's search API lists every dashboard UID from the committed files.
  - No committed dashboard JSON contains `${DS_` or a datasource UID other than `prometheus` or `loki`.
  - Covers AE2: dashboard 15582's server variable lists every node name, and its request panel query returns data for each node.
  - Covers AE2: dashboard 1860's instance variable lists every app node.
  - Covers AE2: the docs' Loki logs dashboard instance variable lists every app node, and returns lines for each.
- **Verification:** A manual pass on one Mac and one Linux host confirms no "datasource not found" panels, and that 9628 and 12708 render after Grafana's Angular-panel migration.

### U9. End-to-end acceptance run and README

- **Goal:** One script proves the acceptance examples on a real lab, and the README gets an engineer from clone to dashboards.
- **Requirements:** R1, R4; AE1–AE5; Success Criteria.
- **Dependencies:** U5–U8.
- **Files:** `tests/e2e.sh`, `README.md`.
- **Approach:**
  1. `tests/e2e.sh` runs `reset`, then `start` with N=2, then all scenario checks gathered from U3–U8, then `stop` and `start` (data kept), then `reset` and `start` with N=3 for AE5. It prints a pass or fail table.
  2. The README covers:
     - prerequisites, including the Rosetta setting and the Apple Virtualization VMM on Docker Desktop
     - license placement
     - `lab.env` settings
     - commands
     - which settings need a reset
     - expected startup times
     - testing a local Parthenon checkout through `PARTHENON_DIR`
     - troubleshooting: per-node install logs, retrying under QEMU, why Node Exporter numbers look alike
- **Test scenarios:**
  - Covers AE4: upload a file through mm-app-1's IP as `sysadmin`, then download it through mm-app-2's IP. The bytes match.
  - Covers R4: after `stop` and `start`, a post created before the stop is still there.
  - Covers R4: after `reset` and `start`, that post is gone and `data/` holds only the new install's files.
  - The full run on Linux x86_64 and on macOS with Docker Desktop passes, and records phase timings against the Success Criteria thresholds.
- **Verification:** `tests/e2e.sh` passes on both supported hosts.

---

## Verification Contract

| Gate | Command | Applies to | Needs |
|---|---|---|---|
| Parthenon lint and unit tests | `make lint`, `make test` (in Parthenon) | U1, U2 | Python venv |
| Parthenon template render | `make render` | U1, U2 | none |
| Parthenon e2e in database mode | `make e2e` with app01 answers set to `mattermost_config_store: database` | U1 | privileged containers, network |
| Shell lint | `shellcheck lab lib/*.sh scripts/*.sh tests/*.sh` | U5–U9 | shellcheck (dev only) |
| Lab fast tests | `tests/lab_test.sh` | U5 | bash only, no Docker |
| Lab acceptance | `tests/e2e.sh` | U3–U9 | Docker, a license in `license/`, network |
| Mac acceptance | `tests/e2e.sh` on macOS with Docker Desktop (Rosetta) | Success Criteria | a Mac with Docker Desktop |
| Visual dashboard check | open Grafana, walk each folder | U8 | browser |

## Definition of Done

- PR1 is open against `mm-tomreeve/implement`, with Parthenon's lint, unit, render and database-mode e2e gates passing. Once merged, `PARTHENON_REF` in `lab.env.example` points at the merged commit.
- `tests/lab_test.sh` and `shellcheck` pass.
- `tests/e2e.sh` passes on Linux x86_64 and on macOS Apple Silicon with Docker Desktop, covering AE1–AE5.
- Measured startup times are recorded in the README against the Success Criteria thresholds.
- The U3 matrix results and the chosen cgroup and storage settings are recorded in the README.
- No abandoned-attempt code remains: unused fallback paths from the spikes are removed, not left behind a flag.
- Per unit: each unit's Verification line holds, and its test scenarios are implemented in `tests/lab_test.sh`, `tests/e2e.sh` or Parthenon's test suites.
