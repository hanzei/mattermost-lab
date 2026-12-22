# Mattermost Lab

A local Mattermost HA cluster installed the way we tell customers to install it,
watched through the observability stack we recommend. It's an internal
evaluation environment for Mattermost engineers, not a customer demo.

- App nodes are amd64 AlmaLinux 9 containers running systemd. On every fresh
  start, [Parthenon](https://github.com/mm-tomreeve/implement) installs Mattermost
  on each one from the official tarball, with node_exporter and an OpenTelemetry
  Collector. The nodes form one cluster, keep their config in the database (so the
  System Console stays editable), and share one data directory, `./data`.
- nginx terminates HTTPS, as the load balancer does on the golden path, with a
  self-signed certificate the lab makes. Behind it, everything stays plain HTTP.
- Postgres, nginx, Prometheus, Grafana and Loki run as stock containers, with the
  Postgres and nginx exporters and a log collector for Postgres and nginx.
- Grafana starts with the published Mattermost, Node Exporter, PostgreSQL and
  NGINX dashboards loaded.
- Every email Mattermost sends (invites, password resets, notifications) goes to
  an [Inbucket](https://inbucket.org) container with a web inbox; nothing leaves
  your machine.
- LDAP and SAML login through [Keycloak](https://www.keycloak.org), with an
  OpenLDAP directory behind it and one LDAP group synced to a team and a
  channel. See [SSO](#sso).
- Optional enterprise search: one Elasticsearch or OpenSearch node of the
  version you pick, with its metrics in Grafana and its logs in Loki. See
  [Search](#search).
- A light, steady load (mattermost-load-test-ng) runs through nginx from startup,
  so the dashboards show real traffic.

## Prerequisites

- macOS on Apple Silicon with Docker Desktop, or Linux x86_64 with Docker Engine.
  Docker Compose v2 is the only other requirement.
- Docker Desktop for Mac: turn on **Use Rosetta for x86_64/amd64 emulation on
  Apple Silicon** (Settings > General) with the **Apple Virtualization framework**
  VMM. Give Docker at least 8 GB of memory, 10 GB with search on.
- Internet access on the first start: images, the Mattermost tarball, Parthenon
  and the load generator's source are downloaded and cached.
- A Mattermost Enterprise license. Cluster mode and metrics need one; the repo
  doesn't ship one. For an internal test license, set
  `MATTERMOST_SERVICE_ENVIRONMENT=test` in `lab.env`.

## Quick start

```sh
cp ~/path/to/your.mattermost-license license/
./lab start
```

When it finishes, `./lab start` prints:

| What | Where | Login |
|---|---|---|
| Mattermost (through nginx) | https://localhost:18065 | `sysadmin` / `Sys@dmin-sample1` |
| Redirect to Mattermost | http://localhost:18080 | |
| Grafana | http://localhost:13000 | `admin` / `admin` |
| Prometheus | http://localhost:19090 | |
| Inbucket, the lab's mail | http://localhost:19001 | |
| Keycloak, the directory and SAML | http://localhost:18081/admin/master/console/#/lab | `admin` / `admin` |

It also prints a personal access token for `sysadmin`, saved in
`.lab/sysadmin.token`, for curl and scripts:

```sh
curl --cacert .cache/tls/lab.crt -H "Authorization: Bearer $(cat .lab/sysadmin.token)" \
  https://localhost:18065/api/v4/users/me
```

The browser warns about Mattermost's certificate until you trust it. On macOS,
`./lab trust` adds it to your login keychain once (see
[Trusting the certificate](#trusting-the-certificate)); or accept the warning.

## Commands

| Command | What it does |
|---|---|
| `./lab start` | Creates or starts the lab. Installs only app nodes that aren't installed yet, seeds sample data once, checks every node joined the cluster, and starts the load. |
| `./lab stop` | Stops every container. Data is kept. |
| `./lab reset` | Deletes the lab's containers, volumes and `./data`. Downloads and nginx's certificate in `.cache/` are kept. |
| `./lab status` | Shows the containers, which app nodes are installed, and the URLs. |
| `./lab mmctl …` | Runs `mmctl --local` on the first app node, e.g. `./lab mmctl user list`. No login needed. |
| `./lab trust` | Trusts nginx's certificate in your macOS login keychain, so browsers stop warning. Asks for your password. Elsewhere it prints the steps. |

## Settings

Copy `lab.env.example` to `lab.env` and change what you need; `lab.env` is
gitignored and wins over the example.

| Setting | Default | Notes |
|---|---|---|
| `NODE_COUNT` | 2 | App nodes. Change it any time: `./lab start` adds or removes nodes and reloads nginx. |
| `MATTERMOST_VERSION` | 12.2.0 | Needs `./lab reset` to change. |
| `MATTERMOST_TARBALL` | empty | A local Mattermost build to install instead of `MATTERMOST_VERSION`. See [Running a build from source](#running-a-build-from-source). |
| `MATTERMOST_SERVICE_ENVIRONMENT` | production | `test` for an internal test license; Mattermost accepts only licenses signed for its environment. Needs `./lab reset` to change. |
| `PARTHENON_REPO`, `PARTHENON_REF` | | The Parthenon commit to install with, downloaded once into `.cache/parthenon/`. |
| `PARTHENON_DIR` | empty | A local Parthenon checkout to use instead, e.g. to test a Parthenon change. |
| `MATTERMOST_PORT`, `GRAFANA_PORT`, `PROMETHEUS_PORT`, `INBUCKET_PORT`, `KEYCLOAK_PORT` | 18065, 13000, 19090, 19001, 18081 | Bound to 127.0.0.1. Need `./lab reset` to change. Mattermost is HTTPS only. |
| `MATTERMOST_HTTP_PORT` | 18080 | Plain HTTP, redirected to `https://localhost:<MATTERMOST_PORT>`. Bound to 127.0.0.1. Needs `./lab reset` to change. |
| `SEARCH_ENGINE` | empty | `elasticsearch` or `opensearch` to run that engine for Mattermost's search; empty for database search. Change it any time. See [Search](#search). |
| `SEARCH_VERSION` | empty | The engine's version. Empty means 8.19.26 for Elasticsearch and 2.19.9 for OpenSearch. Change it any time. |
| `LAB_SUBNET` | 172.29.86.0/24 | Must not overlap another Docker network. Needs `./lab reset` to change. |
| `DB_PASSWORD`, `GRAFANA_ADMIN_PASSWORD`, `KEYCLOAK_ADMIN_PASSWORD` | | Lab-local. Postgres, Grafana and Keycloak take them only when their data is created, so they need `./lab reset` to change. |

`./lab start` refuses to run when a setting that needs a reset has changed since
the lab was created, and says so. It also refuses a lab created before the lab
served Mattermost over HTTPS; run `./lab reset` once.

## Running a build from source

To run Mattermost `master` (or any branch):

```bash
scripts/build-mattermost.sh --master   # or without --master: what your checkouts have checked out
echo 'MATTERMOST_TARBALL=.cache/builds/mattermost-enterprise-linux-amd64.tar.gz' >> lab.env
./lab start
```

- The script builds the server and webapp for linux/amd64 from the `mattermost`
  repo (`MATTERMOST_SRC`, else `~/src/mattermost/mattermost`) and the
  `enterprise` repo beside it. It repacks a Mac build into the release layout
  Parthenon needs, and leaves out the prepackaged plugins, which the lab doesn't
  need.
- `--master` fetches both repos and builds `origin/master` in worktrees of them
  under `.cache/src/`, so your checkouts stay on whatever branch they're on. The
  first run is slow (webapp `node_modules`, a cold Go cache); later runs reuse
  them. To update the lab to the latest `master`:
  `scripts/build-mattermost.sh --master && ./lab start`.
- `./lab start` copies the build into each node and installs it with Parthenon's
  `mattermost_tarball`, so it needs a Parthenon with that answer
  ([mm-tomreeve/implement#57](https://github.com/mm-tomreeve/implement/pull/57));
  until that is merged, point `PARTHENON_DIR` at a checkout of its branch.
- Rebuild and run `./lab start` again to deploy a new build: every node is
  reinstalled, node 1 first, through Parthenon's upgrade path (stop, `pg_dump`,
  new directory under `/opt`, move the symlink). The same build twice changes
  nothing. Each upgrade leaves the old build and a database dump in the node.
- A build older than the one installed is refused, and so is going back to a
  release from a build. Run `./lab reset` for either.

## How a start works

1. Preflight: exactly one license file in `license/`, Docker and Compose, amd64
   emulation, free ports, a free subnet, Docker memory, settings that need a reset.
2. Generates the per-node files in `.lab/` from `NODE_COUNT`: the app node
   services, Prometheus targets and nginx upstreams, plus nginx's HTTP redirect.
   On the first start it makes nginx's self-signed certificate, for `localhost`
   and `nginx`, in `.cache/tls/` with nginx's image. `./lab reset` keeps it.
3. Starts the stock services and the app nodes. App nodes are never recreated,
   since that would throw away their install.
4. Checks every node can read, write and delete in the shared data directory.
5. Runs Parthenon's `install.sh` on node 1 alone (it runs the migrations and
   seeds the config in the database), then on the other new nodes in parallel. A
   node counts as installed once `install.sh` succeeds there; a failed or
   interrupted node is retried on the next start.
6. Waits for every node to answer, seeds sample data with `mmctl sampledata`
   (once per database), creates the `sysadmin` token if `.lab/sysadmin.token`
   doesn't exist (`./lab reset` deletes it), points every node's SMTP at
   Inbucket and turns on email notifications and invitations, checks the
   cluster status lists every node with one config, and starts the load. The
   SMTP settings are set on every start, so an SMTP change made in the System
   Console is undone by the next `./lab start`.
7. Sets up SSO once per lab, before the cluster check: syncs the directory into
   Keycloak, sets Mattermost's LDAP and SAML settings, uploads Keycloak's
   signing certificate, and links the `staff` group. `.lab/sso.done` marks it
   done (`./lab reset` deletes it). After that the System Console owns those
   settings: later starts don't touch them.
8. With `SEARCH_ENGINE` set, starts that engine with the stock services, and
   after SSO points Mattermost at it and queues the bulk index. See
   [Search](#search).

## SSO

Keycloak's admin console is the one place to change the directory. It writes
users, emails and group memberships through to OpenLDAP, so Mattermost's next
LDAP sync and the next SAML login both see the change. The directory and
Keycloak keep your edits across `./lab stop` and `./lab start`; `./lab reset`
brings back the seed data.

Every password equals the username. Emails are `<username>@planetexpress.test`.

| Group | Members |
|---|---|
| `crew` | `fry`, `leela`, `bender` |
| `management` | `professor`, `hermes` |
| `staff` | the `crew` group, `amy`, `zoidberg`, `scruffy` |

`kif` and `nibbler` are in no group. `staff` is linked in Mattermost to the
invite-only team `planet-express` and its private channel `delivery`, with
membership synced, so a sync has to resolve the nested `crew` group.

- **One login method per account.** Mattermost ties each account to LDAP or
  SAML, not both. The setup logs `fry`, `leela` and `bender` in once with LDAP,
  so they start as LDAP accounts and are in `delivery`. Any other user's first
  login, LDAP or the **Keycloak** button, decides theirs.
- **Group sync.** A directory user joins `planet-express` and `delivery` only
  after their first login and the next sync. Run a sync with **Synchronize
  Now** in System Console > AD/LDAP, or `./lab mmctl ldap sync`.
- **SAML matching.** SAML is synced with LDAP and matches users on the LDAP
  `entryUUID` (Keycloak's `LDAP_ID`), as customers are told to set it up. To
  match on email instead, which is what breaks when an email changes, clear
  **Id Attribute** in System Console > SAML 2.0. An LDAP sync that runs between
  an email change and the next SAML login can update or deactivate the account
  first, so note when syncs run.
- **The directory admin.** `uid=admin,dc=planetexpress,dc=test` / `admin`, for
  `ldapsearch` in the `openldap` container:
  `docker exec mattermost-lab-openldap-1 ldapsearch -x -H ldap://localhost -D uid=admin,dc=planetexpress,dc=test -w admin -b dc=planetexpress,dc=test`.
- **Nested groups are read-only in Keycloak.** Change memberships there; change
  the nesting in LDAP if a ticket needs it.
- Keycloak runs in development mode on plain HTTP, and Mattermost reaches the
  directory over plain LDAP.

## Search

Set `SEARCH_ENGINE` (and `SEARCH_VERSION` for a specific version) in `lab.env`
and run `./lab start`:

```bash
echo 'SEARCH_ENGINE=opensearch' >> lab.env
echo 'SEARCH_VERSION=2.19.1' >> lab.env    # optional
./lab start
```

- **What you get.** One node of the engine, `elasticsearch` or `opensearch` on
  the lab network, on plain HTTP with security off. Mattermost has indexing,
  searching and autocomplete on, and the engine has the `analysis-icu` plugin,
  which Mattermost's post index needs. The engine gets a 1 GB heap.
- **The bulk index.** Start queues a bulk index of the existing posts, users,
  channels and files, and doesn't wait for it. Watch it in System Console >
  Environment > Elasticsearch; searches miss older posts until it finishes.
- **Switching.** Change `SEARCH_ENGINE` or `SEARCH_VERSION` and run
  `./lab start`. It deletes the old engine and its index, points Mattermost at
  the new one and queues a new bulk index; posts and users stay. Switching
  between Elasticsearch and OpenSearch also restarts Mattermost on each node in
  turn, since Mattermost picks its search code only when it starts. Empty
  `SEARCH_ENGINE` to turn search off.
- **Your changes stick.** Starting again with the same engine and version
  leaves Mattermost's search settings alone, so changes made in the System
  Console for a repro survive a restart.
- **Versions.** Mattermost supports Elasticsearch 8 and 9 and OpenSearch 2
  and 3. Other versions run: Mattermost logs a warning and connects anyway.
  The image is built from the official one on the first start with a version,
  which downloads the plugin.
- **Looking inside.** Grafana has an Elasticsearch Exporter dashboard under
  **search**, and the engine's log is in Loki as `service_name="search"`. There
  is no Kibana or OpenSearch Dashboards and no host port; query the engine from
  its container, for example
  `docker exec mattermost-lab-opensearch-1 curl -s localhost:9200/_cat/indices`.

## Expected start times

Measured on an Apple Silicon Mac. The targets are 15 minutes for a first start
with empty caches and 10 minutes for a start after `reset` with warm caches.

| Host | First start, empty caches | After reset, warm caches |
|---|---|---|
| OrbStack, Rosetta | not measured yet | about 5 min 15 s (316 s, two nodes) |
| Docker Desktop, Rosetta | not run yet | not run yet |
| Linux x86_64 | not run yet | not run yet |

## Host notes

App nodes are amd64 on every host, so on Apple Silicon they run under emulation.

| Host | systemd boots (private cgroup namespace) | Shared `./data` bind mount | Notes |
|---|---|---|---|
| OrbStack (macOS, Rosetta) | yes, `running` in about 2 s | yes | Best effort. OrbStack ignores `chown` on bind mounts: every file shows as `root:root` mode 0666, but UID 2000 on any node can read, write and delete. |
| Docker Desktop for Mac, Rosetta | not run yet | not run yet | |
| Docker Desktop for Mac, QEMU | not run yet | not run yet | |
| Linux, Docker Engine, cgroup v2 | not run yet | not run yet | |

chronyd's seccomp filter fails to load in some container runtimes (seen on
OrbStack), so the node image turns it off.

## Testing a Parthenon change

Point `PARTHENON_DIR` in `lab.env` at your checkout. Each install copies it into
the node, leaving out `.git`, `.venv`, `collections` and test output. Installed
nodes aren't reinstalled; run `./lab reset` first, or delete a node's marker
(`docker exec mattermost-lab-mm-app-2-1 rm /var/lib/mattermost-lab/installed`) to reinstall
just that node on the next start.

## Trusting the certificate

nginx's certificate is self-signed, valid for `localhost` and `nginx` for 825
days, and is not a CA, so trusting it vouches for the lab and nothing else. It
lives in `.cache/tls/` and survives `./lab reset`, so you trust it once.

- **macOS, Safari and Chrome:** run `./lab trust`. It adds `.cache/tls/lab.crt`
  to your login keychain, trusted for TLS, and macOS asks for your password.
  Restart the browser if it was open.
- **Firefox:** it keeps its own store. Accept the warning once and Firefox
  remembers the exception, or import `.cache/tls/lab.crt` under Settings >
  Privacy & Security > Certificates > View Certificates > Servers.
- **Linux, Chrome and Chromium:** `./lab trust` prints the `certutil` command
  for your browser's store.

To get a new certificate, stop the lab, delete `.cache/tls/` and run
`./lab start`. Then remove the old one from Keychain Access (it is named
`localhost`) and run `./lab trust` again.

## Troubleshooting

- **The cluster check fails and Mattermost says the license is a test license.**
  Set `MATTERMOST_SERVICE_ENVIRONMENT=test` in `lab.env` and run `./lab reset`
  and `./lab start`.
- **An install failed.** `./lab start` prints the last 40 lines; the full log is
  `.lab/logs/<node>-install.log`. Fix the cause and run `./lab start` again; it
  retries only the nodes that aren't installed.
- **amd64 emulation is slow or broken.** On Docker Desktop, try the QEMU VMM
  instead of Rosetta.
- **Node Exporter shows the same numbers for every node.** node_exporter runs
  inside each node container, so it reports the whole Docker VM. The dashboard
  still lists every node.
- **The browser warns about the certificate.** Expected until you trust it; see
  [Trusting the certificate](#trusting-the-certificate). Inside the lab, the load
  and the tests trust only that certificate, with verification on.
- **No HSTS header.** The golden path sends `Strict-Transport-Security`; the lab
  doesn't. HSTS covers the whole `localhost` host name, so a browser that trusted
  the lab's certificate would force HTTPS on every local dev server for two years.
- **Getting into a node.** `docker exec -it mattermost-lab-mm-app-1-1 bash`, then
  `journalctl -u mattermost` or `/var/log/mattermost/mattermost.log`.

## Tests

- `tests/lab_test.sh`: fast, no Docker. Preflight, generated files, dashboards
  and the order of the setup steps, SSO and search included.
- `tests/e2e.sh`: the acceptance run against a real lab. Needs a license and
  internet access, and takes about 40 minutes; it installs nodes several times
  and switches search from OpenSearch to Elasticsearch to off.
  Your `lab.env` is kept. Until Parthenon issue
  [#55](https://github.com/mm-tomreeve/implement/issues/55) is fixed, the
  "Mattermost logs from every node reach Loki" check can fail after a fresh
  start, when a newly installed node logs nothing for a few minutes.
- `shellcheck lab lib/*.sh scripts/*.sh tests/*.sh`
- `scripts/fetch-dashboards.sh` refreshes the committed dashboards (maintainers).
