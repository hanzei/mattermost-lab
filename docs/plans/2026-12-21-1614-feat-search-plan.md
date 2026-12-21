---
title: Elasticsearch and OpenSearch for the Lab - Plan
type: feat
date: 2026-12-21
topic: search
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# Elasticsearch and OpenSearch for the Lab - Plan

## Goal Capsule

- **Objective:** An engineer can reproduce a Mattermost search ticket on the engine and version the customer runs, Elasticsearch or OpenSearch, by changing a line in `lab.env` and running `./lab start`, with nothing to set up in the System Console.
- **Means:** one single-node search engine as a container on the lab network, built from the engine's official image. A `lab.env` setting turns it on and picks the engine and version, and `./lab start` points Mattermost at it and starts the bulk index.
- **Product authority:** the Product Contract below. Calls, rtcd and the other areas in the foundation plan's "Search and Calls" note are not in active scope.
- **Execution profile:** commits straight to `master` (the repo allows it), units U1 to U6 in order.
- **Stop conditions:** stop and ask if Mattermost doesn't create its index templates in a new engine after the settings change and any restart (KTD5, KTD6), or if an engine can't run with `analysis-icu` on the host's architecture.
- **Open blockers:** none.
- **Finishing:** the executor implements and runs `tests/lab_test.sh` and `shellcheck`. `tests/e2e.sh` resets the user's running lab, so it runs only after the user says the lab is free.

---

## Product Contract

Product Contract preservation: unchanged in meaning. The engine-container Key Decision and the Means now say "built from the official image" instead of "stock", because each engine needs a plugin added (KTD1). Planning answered the outstanding questions, so that section moved into the Planning Contract (KTD1 to KTD9), and the Dependencies note on supported versions now cites 12.2.0.

### Summary

The lab gains optional enterprise search. With `SEARCH_ENGINE` set in `lab.env`, `./lab start` runs one Elasticsearch or OpenSearch node of the chosen version and turns on indexing, search and autocomplete in Mattermost. It also queues a bulk index of the data already there. Changing the engine or version on an existing lab switches it in place, keeping posts and users. The engine's metrics and logs join the lab's Grafana and Loki.

### Problem Frame

Search tickets often depend on the engine and its major version: a customer on Elasticsearch 8 against one on OpenSearch 2, or one on a version Mattermost no longer supports. The lab has no search engine today, so these tickets run on database search or on an engine set up by hand. In CS-Repro-Mattermost, a freshly configured Elasticsearch also didn't index until someone pressed "Test connection" in the System Console and then purged and reindexed (CS-Repro #10). Doing that by hand on every repro is the step people get wrong.

### Key Decisions

- **One engine at a time, picked in `lab.env`.** Covers both engines while only one JVM runs. Governs R1, R2. (session-settled: user-directed — chosen over OpenSearch only, Elasticsearch only, and both running at once: two JVMs under emulation cost too much memory.)
- **Off by default.** Labs that don't need search stay lighter and start faster. Governs R1. (session-settled: user-directed — chosen over on by default.)
- **A single-node cluster.** Covers indexing, search, purge, reindex and the bulk index job across app nodes, at the lowest memory cost. Governs R3. (session-settled: user-directed — chosen over a three-node cluster and a node count in `lab.env`.)
- **The version is a `lab.env` setting with a pinned default per engine.** Tickets need the customer's version, including ones Mattermost logs as unsupported. Governs R2. (session-settled: user-directed — chosen over one pinned version per engine.)
- **Changing the engine or version switches it on `./lab start`, without a reset.** Engines can be compared on the same posts and users. Governs R7, R8. (session-settled: user-directed — chosen over requiring `./lab reset`.)
- **`./lab start` queues the bulk index and doesn't wait for it.** Start stays fast; progress shows in the System Console. Governs R6. (session-settled: user-directed — chosen over waiting until the index is complete; the user first picked waiting, then changed it.)
- **Plain HTTP with the engine's security turned off.** Nothing can fail on certificates or passwords, the same choice the lab made for LDAP. Governs R4. (session-settled: user-directed — chosen over HTTPS with a username and password.)
- **Containers from the official engine images, not Parthenon machines.** Parthenon has an `opensearch` role but no Elasticsearch role, so it can't cover the switch in R1. Keycloak and OpenLDAP already run as containers. Governs R1. (session-settled: user-approved — proposed with that reason; the user went on without objection.)

### Requirements

**Choosing the engine**

- R1. A `SEARCH_ENGINE` setting in `lab.env` is empty by default, which means no engine and database search. It also accepts `elasticsearch` or `opensearch`.
- R2. A `SEARCH_VERSION` setting picks the engine's version. When it's empty, the lab uses a pinned default for the chosen engine, a release Mattermost supports.
- R3. With search on, the lab runs one node of the chosen engine on the lab network, and its index data survives `./lab stop` followed by `./lab start`.
- R4. Mattermost reaches the engine over plain HTTP with no username or password.

**Mattermost configuration**

- R5. With search on, `./lab start` points Mattermost at the engine with the matching backend and turns on indexing, searching and autocomplete.
- R6. `./lab start` makes sure the existing posts, users, channels and files get indexed by queuing the bulk index, and returns without waiting for it. This covers the CS-Repro #10 case: no System Console steps are needed for a new engine to index.
- R7. Changing `SEARCH_ENGINE` or `SEARCH_VERSION`, including turning search on for the first time, takes effect on the next `./lab start` without `./lab reset`. The previous engine and its index data are removed, and R5 and R6 apply to the new one.
- R8. Emptying `SEARCH_ENGINE` on an existing lab turns indexing, searching and autocomplete off in Mattermost on the next `./lab start` and removes the engine and its index data. Posts and users stay.
- R9. When the engine and version haven't changed, `./lab start` doesn't re-apply search settings or queue a new bulk index, so System Console changes made for a repro survive a restart.

**Monitoring**

- R10. With search on, the lab's Prometheus scrapes the engine's metrics, and Grafana has a dashboard showing cluster health, indexing rate and query latency.
- R11. With search on, the engine's logs reach the lab's Loki next to the other services' logs.

**Access and docs**

- R12. `./lab start`, `./lab status` and the README show whether search is on, and which engine and version are running.
- R13. The README explains how to turn search on, switch engines or versions, and turn it off, and which versions Mattermost supports.

### Key Flows

- F1. Reproduce a ticket on the customer's engine
  - **Trigger:** A ticket reports a search problem on OpenSearch 2.x.
  - **Steps:** The engineer sets `SEARCH_ENGINE=opensearch` and `SEARCH_VERSION` to the customer's version in `lab.env`, runs `./lab start`, waits for the bulk index job in the System Console to finish, then searches.
  - **Outcome:** Mattermost searches through OpenSearch on the lab's existing data.
  - **Covered by:** R1, R2, R5, R6, R7
- F2. Compare engines on the same data
  - **Trigger:** The engineer wants to know whether the problem is specific to one engine.
  - **Steps:** They change `SEARCH_ENGINE` to the other engine and run `./lab start` again.
  - **Outcome:** The old engine is gone, the new one is indexing the same posts, and the repro state in the database is intact.
  - **Covered by:** R7, R9

### Acceptance Examples

- AE1. **Covers R1, R5, R6.** Given a fresh lab with `SEARCH_ENGINE=elasticsearch` and `SEARCH_VERSION` empty, when `./lab start` finishes, Mattermost's search settings point at the engine and are on, and a bulk index job is queued or running. Once it succeeds, searching for a word from a sample-data post finds that post.
- AE2. **Covers R7.** Given a running lab on Elasticsearch, when `SEARCH_ENGINE` changes to `opensearch` and `./lab start` runs, no Elasticsearch container or index volume is left, Mattermost's backend is `opensearch`, and a new bulk index job is queued.
- AE3. **Covers R9.** Given a lab with search on whose engine and version haven't changed, when an engineer turns autocomplete off in the System Console and runs `./lab stop` and `./lab start`, autocomplete stays off and no new bulk index job is queued.
- AE4. **Covers R8.** Given a lab with search on, when `SEARCH_ENGINE` is emptied and `./lab start` runs, indexing, searching and autocomplete are off in Mattermost, no engine container or index volume remains, and the database still holds the same posts.
- AE5. **Covers R2.** Given `SEARCH_VERSION` set to a version Mattermost logs as unsupported, `./lab start` still runs it and points Mattermost at it.

### Scope Boundaries

- No Kibana or OpenSearch Dashboards, and no host port to the engine's REST API. The engineer reaches the engine through the System Console or `docker exec`. (The user chose against both.)
- No multi-node search cluster, so no shard placement or node-failure repros.
- No TLS or authentication on the engine.
- No waiting on `./lab start` for the bulk index to finish.
- Calls and rtcd stay a separate later area.

### Dependencies / Assumptions

- Mattermost's search needs an Enterprise license. The lab already brings one (BYO).
- In Mattermost 12.2.0, the lab's default, and on master, the supported majors are Elasticsearch 8 and 9 and OpenSearch 2 and 3. Mattermost logs other versions as unsupported but still connects (`server/enterprise/elasticsearch/elasticsearch/elasticsearch.go:36`, `server/enterprise/elasticsearch/opensearch/opensearch.go:38` in the Mattermost monorepo).
- The official Elasticsearch and OpenSearch images are multi-arch, so the engine runs natively and not under amd64 emulation.

### Sources / Research

- `docs/plans/2026-11-26-1146-feat-golden-path-foundation-plan.md` line 65: the "Search and Calls" note, CS-Repro #10.
- `docs/plans/2026-12-20-1247-feat-sso-ldap-saml-plan.md`: the precedent for stock containers, one-time seeding that leaves System Console changes alone, and plain-protocol defaults.
- `lib/seed.sh` (`setup_sso`, `set_email_settings`): how start applies Mattermost settings over mmctl in local mode.
- `ElasticsearchSettings.Backend` (`elasticsearch` or `opensearch`) in `server/public/model/config.go` of the Mattermost monorepo; `Sniff` defaults to true there.
- `server/channels/app/platform/searchengine.go` at `v12.2.0`: the config listener and the search engine watcher, which start or restart the engine when `EnableIndexing` or `ConnectionURL` changes (MM-67433, MM-71424). `TestConfig` has no side effects since MM-71424.
- `server/enterprise/elasticsearch/common/templates.go`: the `mm_lowercaser` analyzer uses `icu_tokenizer` and `icu_normalizer`, so the engine needs `analysis-icu`.
- `server/channels/api4/job_local.go`: local mode can create jobs, so the bulk index can be queued over the local socket.
- Parthenon `roles/opensearch_exporter`: Parthenon uses prometheus-community's `elasticsearch_exporter` for OpenSearch too. Its `roles/opensearch` installs `analysis-icu`.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **One small image per engine that adds `analysis-icu` to the official image.** Mattermost's post index template uses `icu_tokenizer` and `icu_normalizer`, which the stock images don't ship, so a fresh engine would reject the template. `images/elasticsearch/Dockerfile` and `images/opensearch/Dockerfile` take the version as a build argument, start from `docker.elastic.co/elasticsearch/elasticsearch` or `opensearchproject/opensearch`, and install the plugin with the engine's own plugin tool. The tag is the version from `lab.env` (R2), so these images are pinned by tag, not digest, unlike the lab's other images. Building downloads the plugin once per version, and Docker's cache keeps it.
- KTD2. **Defaults are Elasticsearch 8.19.x and OpenSearch 2.19.x, the latest patch of each at implementation time.** Those are the majors customers run most, and 12.2.0 supports both. Elasticsearch 9 and OpenSearch 3 are one `SEARCH_VERSION` away. `SEARCH_VERSION` must look like `8.19.4`, and any such value is accepted, including majors Mattermost calls unsupported (AE5).
- KTD3. **Two compose services, `elasticsearch` and `opensearch`, each in its own profile with its own data volume, and both with the network alias `search`.** The hostname differs per engine, so switching engines changes `ConnectionURL`, which Mattermost's watcher treats as a reconnect. The alias gives the exporter one fixed address. `compose()` activates every profile, as it already does for `load`, so `stop`, `down -v` and `ps` reach the engine. `up` always names its services, so an inactive engine never starts. The engine runs with single-node discovery, security off (R4), the disk watermarks off so a full laptop disk can't make indices read-only, and a 1 GB heap. A healthcheck asks `_cluster/health`.
- KTD4. **`.lab/search.env` records the engine and version that Mattermost was last set up with. It is not a reset-required setting.** `./lab start` compares it with `lab.env`. If they match, start only makes sure the engine container is up (R9). If they differ, the containers phase removes the recorded engine's container and data volume, and the search phase sets Mattermost up for the new one (R7, R8). The record is written only after the whole search phase succeeds, so a failed switch is retried on the next start. The removal is idempotent. `./lab reset` deletes the record along with the volumes. This follows the `sso.done` marker pattern, carrying the applied values instead of a flag.
- KTD5. **Mattermost reconnects through its own config listener, with indexing turned off first and on last, and restarts when `Backend` changes.** In 12.2.0, the config listener's watcher starts the engine when `EnableIndexing` turns on and restarts it when `ConnectionURL` changes. But it reuses the engine object it was built with: Mattermost picks the Elasticsearch or OpenSearch implementation, and the indexer and aggregator jobs, from `Backend` only when the server starts (`server/enterprise/elasticsearch/init.go`, `initEnterprise` in `server/channels/app/platform/service.go`). So when the `Backend` the step sets differs from the one Mattermost had before, the step restarts Mattermost on each app node in turn, waiting for each to answer before the next. That covers the first start with OpenSearch, since the default backend is `elasticsearch`, and every switch between engines. A version change on the same engine doesn't restart. CS-Repro #10 predates this, and `TestConfig` has had no side effects since MM-71424. So no "Test connection" is needed. The search step sets `EnableIndexing` false, then `Backend`, `ConnectionURL` (`http://elasticsearch:9200` or `http://opensearch:9200`), empty `Username` and `Password`, and `Sniff` false. The default `Sniff` true doesn't suit a single node on the Docker network. Last, it sets `EnableIndexing`, `EnableSearching` and `EnableAutocomplete` true. Toggling indexing covers a version change too, where the URL stays the same. A fresh engine has no indices, so nothing needs a purge.
- KTD6. **"Mattermost is connected" means its index templates exist in the engine. Then the bulk index is queued over the local socket.** The engine's `Start` creates the `posts`, `channels`, `users` and `files` templates, so the search step polls `_index_template` from inside the engine container, with a deadline like `wait_for_nodes`. It then POSTs an `elasticsearch_post_indexing` job to `/api/v4/jobs` through `local_api`, the way `seed_sample_data` reads jobs, and returns without waiting (R6). If the templates don't appear in time, start fails with the engine's last log lines and a pointer to the System Console's search page.
- KTD7. **Metrics come from prometheus-community's `elasticsearch_exporter`, which reads both engines.** This matches Parthenon's `opensearch_exporter` role. It runs as `search-exporter` in both profiles against `http://search:9200`. Prometheus gets the `search` job from a generated file_sd target, which is empty when search is off, so a lab without search shows no failed target. Grafana gets the exporter's published dashboard through `scripts/fetch-dashboards.sh` (R10).
- KTD8. **The engine logs to files on a shared `search-logs` volume, which the existing log collector tails.** This is the nginx pattern, with no Docker socket needed. Elasticsearch writes JSON files with `ES_LOG_STYLE=file`. OpenSearch needs file logging turned on in its image. Both engines share the volume and `./lab reset` clears it, while a switch removes only index data. While the collector runs, it holds the log volume open, so the volume can't be removed then anyway (R11).
- KTD9. **Preflight's memory warning rises from 8 GB to 10 GB when search is on.** The heap is 1 GB, plus the JVM's overhead.

### High-Level Technical Design

What `./lab start` does for each combination of the record and `lab.env`. Directional, not a specification.

| Record (`.lab/search.env`) | `lab.env` | Containers phase | Search phase |
|---|---|---|---|
| none | search off | nothing | nothing |
| none | engine E, version V | build and start E | set up Mattermost for E, wait for templates, queue bulk index, write record |
| E, V | E, V | start E (no change) | "search unchanged", nothing else (R9) |
| E, V | E, V2 | remove E and its volume, build and start E at V2 | as for a new engine |
| E, V | F, any | remove E and its volume, build and start F | as for a new engine |
| E, V | search off | remove E, its volume and the exporter | turn indexing, searching and autocomplete off, delete record (R8) |

The search phase, as directional pseudo-code:

```text
if lab.env matches the record: say "search unchanged" and return
if search is off: set the three Enable* settings false, delete the record, return
wait for the engine's healthcheck (deadline)
read Mattermost's current Backend
config set EnableIndexing false
config set Backend, ConnectionURL, Username "", Password "", Sniff false
config set EnableIndexing true, EnableSearching true, EnableAutocomplete true
if Backend differs from the value read before the change: restart Mattermost on each node in turn, waiting for each to answer
poll the engine's _index_template until Mattermost's templates exist (deadline)
POST {"type":"elasticsearch_post_indexing"} to /api/v4/jobs over the local socket
write the record
```

The phase runs after "Setting up SSO" and before "Checking the cluster", so a node that is still reconnecting doesn't race the cluster check.

### Assumptions

- On the configured version, Mattermost's config change reaches every app node through the cluster, and each node's watcher reconnects. Only one node needs to create the templates for the check in KTD6 to pass.
- A rolling restart, one app node at a time, keeps the cluster and the load up. The load can see brief errors while a node restarts, and that's acceptable in the lab.
- Building the engine image needs internet access to the engine's plugin repository, like the lab's other downloads.

### Deferred to Implementation

- The exact default patch versions, checked against the registries when U2 is built.
- How OpenSearch's image writes logs to files: an environment setting if it has one, otherwise a small `log4j2.properties` override in its image.
- The dashboard's grafana.com ID and revision, and which of its panels need data source rewrites in `fetch-dashboards.sh`.

---

## Implementation Units

### U1. Search settings

- **Goal:** `SEARCH_ENGINE` and `SEARCH_VERSION` in `lab.env`, validated, with per-engine defaults, and the higher memory warning.
- **Requirements:** R1, R2. KTD2, KTD9.
- **Dependencies:** none.
- **Files:** `lab.env.example`, `lib/settings.sh`, `lib/preflight.sh`, `tests/lab_test.sh`.
- **Approach:** add both settings to `lab.env.example` with a comment naming the supported majors. In `validate_settings`, accept an empty engine, `elasticsearch` or `opensearch`, and a version that is empty or looks like `N.N.N`. Fill in the default version for the chosen engine, and export both for compose. They stay out of `RESET_REQUIRED_SETTINGS` (KTD4). `check_memory` warns below 10 GB when search is on.
- **Patterns to follow:** the `MATTERMOST_VERSION` and `MATTERMOST_SERVICE_ENVIRONMENT` checks in `validate_settings`.
- **Test scenarios:**
  - `SEARCH_ENGINE=solr` fails start with a message naming the allowed values.
  - `SEARCH_ENGINE=opensearch` with `SEARCH_VERSION=2.x` fails start with the expected version format.
  - `SEARCH_ENGINE=elasticsearch` with no version uses the Elasticsearch default.
  - Changing `SEARCH_ENGINE` on a lab with a state file doesn't trigger the "settings changed, run reset" error.
  - `SEARCH_ENGINE=elasticsearch` with `SEARCH_VERSION=7.17.25` is accepted, though Mattermost calls 7 unsupported (AE5).
  - With search on and 9 GB of Docker memory, preflight warns. With search off, it doesn't.
- **Verification:** `tests/lab_test.sh` passes, including the new cases.

### U2. Engine images and compose services

- **Goal:** both engines and the exporter defined in compose, built with `analysis-icu`, never started unless named.
- **Requirements:** R3, R4. KTD1, KTD3, KTD7.
- **Dependencies:** U1.
- **Files:** `images/elasticsearch/Dockerfile` (new), `images/opensearch/Dockerfile` (new), `compose.yaml`, `lib/lifecycle.sh` (`compose()` profiles), `tests/lab_test.sh`.
- **Approach:** write the two Dockerfiles (KTD1). In `compose.yaml`, add the services with `build` and a version-tagged local `image`. Each gets profiles, hostname, the alias `search`, its data volume, the shared `search-logs` volume, the environment for single node, security off, watermarks off and a 1 GB heap, the healthcheck, and `restart: unless-stopped`. Add `search-exporter` with the exporter image pinned by tag and digest, in both profiles. In `compose()`, activate the `elasticsearch` and `opensearch` profiles next to `load`.
- **Patterns to follow:** the `loadtest` service, which is built locally and has its own profile. The Keycloak service's comment style.
- **Test scenarios:**
  - `docker compose config -q` passes with search off and with each engine on.
  - With search off, the stock-services `compose up` call names no engine or exporter (fake docker log).
- **Verification:** both images build on the host, and a throwaway run of each reports `analysis-icu` in `_cat/plugins`.

### U3. Starting, switching and removing the engine

- **Goal:** the containers phase brings the configured engine up and removes an engine that no longer matches the record.
- **Requirements:** R3, R7, R8. KTD4.
- **Dependencies:** U2.
- **Files:** `lib/lifecycle.sh` (`cmd_start`, `cmd_reset`), `lib/render.sh` (search target file), `tests/lab_test.sh`.
- **Approach:** add a helper for the record path, next to `sso_marker`. In the containers phase, if the record names a different engine or version than `lab.env`, stop and remove the recorded engine's container and its data volume. If search is now off, remove the exporter too. Then build and `up -d` the configured engine and the exporter. `cmd_reset` deletes the record before `down -v`, the same way it deletes the SSO marker. `render_files` writes `prometheus/targets/search.json`, empty when search is off.
- **Patterns to follow:** `cmd_reset`'s marker handling. The `render_targets` and `write_file` pair.
- **Test scenarios:**
  - A record of `elasticsearch 8.19.x` with `lab.env` set to `opensearch` removes the `elasticsearch` container and the `mattermost-lab_elasticsearch-data` volume, then starts `opensearch`.
  - A record matching `lab.env` removes nothing and starts the engine.
  - A record with search now off removes the engine and the exporter and starts neither.
  - A version change on the same engine removes and recreates that engine's volume.
  - `./lab reset` deletes the record.
  - The search target file is `[]` with search off, and names `search-exporter:9114` with search on.
- **Verification:** `tests/lab_test.sh` passes, and the docker calls appear in the order expected.

### U4. Setting Mattermost up for search

- **Goal:** the "Setting up search" phase points Mattermost at the engine, confirms the connection, queues the bulk index and writes the record. Or it turns search off.
- **Requirements:** R5, R6, R7, R8, R9. KTD4, KTD5, KTD6.
- **Dependencies:** U3.
- **Files:** `lib/seed.sh` (`finish_start`, new `setup_search`), `tests/lab_test.sh`.
- **Approach:** follow the pseudo-code in the High-Level Technical Design. Settings go through `mmctl --local config set`, as `sso_config_set` does, logging to `.lab/logs/search.log`. The template poll and the job POST run inside node 1 or the engine container, like `local_api`. Each failure names the log.
- **Patterns to follow:** `setup_sso` (once-only guard, log file, `die_with_log`), `seed_sample_data` (job polling over the local socket), `wait_for_nodes` (deadlines). The restart is `systemctl restart mattermost` in each node container, followed by the same ping wait as `wait_for_nodes` for that node.
- **Test scenarios:**
  - On a first start with search on, the settings are set in order: `EnableIndexing false` first, then the connection settings with `Sniff false`, then the three `Enable*` true. The job POST follows, and the record is written.
  - Switching from `elasticsearch` to `opensearch` restarts Mattermost on every node, one at a time, before the template poll and the job POST. A first start with `opensearch` does too.
  - A first start with `elasticsearch`, or a version change on the same engine, restarts no node.
  - On a second start with the same settings, no `config set` for `ElasticsearchSettings` and no job POST happen (covers AE3).
  - A refused `config set` fails start, names `.lab/logs/search.log`, and leaves no record.
  - Turning search off sets the three `Enable*` false and deletes the record.
  - Templates that never appear fail start after the deadline with the engine's log tail.
- **Verification:** `tests/lab_test.sh` passes, and a live start against the user's lab, once they say it's free, reaches "Setting up search" and queues the job.

### U5. Metrics and logs

- **Goal:** the engine's metrics in Prometheus and Grafana, and its logs in Loki.
- **Requirements:** R10, R11. KTD7, KTD8.
- **Dependencies:** U2, U3.
- **Files:** `config/prometheus/prometheus.yml`, `scripts/fetch-dashboards.sh`, `config/grafana/dashboards/search/` (new, generated), `config/otel/collector.yaml`, `compose.yaml` (collector volume mount), `images/opensearch/` (file logging, if needed).
- **Approach:** add a `search` job with file_sd from `targets/search.json`. Add the exporter's dashboard to `DASHBOARDS` and run the script to write it. Mount `search-logs` read-only into the log collector. Add a file_log receiver for the engine's log files, with severity from the log level and `service.name` set to the engine, then add it to the `logs/files` pipeline.
- **Patterns to follow:** the nginx receivers and their severity mapping, and the existing `DASHBOARDS` entries.
- **Test scenarios:**
  - e2e: with search on, `up{job="search"}` is 1, and the dashboard is provisioned in Grafana.
  - e2e: Loki has lines whose `service_name` is the running engine.
- **Verification:** with a live engine, the dashboard shows cluster health, and the engine's startup lines show up in Loki.

### U6. Status, docs and the e2e scenario

- **Goal:** the engine is visible in the start and status output, documented in the README, and covered end to end.
- **Requirements:** R12, R13. AE1, AE2, AE4.
- **Dependencies:** U4, U5.
- **Files:** `lib/lifecycle.sh` (`print_access`), `README.md`, `tests/e2e.sh`, `tests/e2e_checks.py`.
- **Approach:** `print_access` adds a line with the engine and version when search is on. The README gets a Search section: turning it on, switching, turning it off, the supported majors, the bulk index job's place in the System Console, the higher memory, and the fact that Kibana and a host port are left out. The e2e run gets one scenario on the current lab:
  1. Start with OpenSearch and wait for the bulk index job to succeed, then search for a word from a known post (AE1).
  2. Switch to Elasticsearch: check that no `opensearch` container or volume is left, that `Backend` is `elasticsearch`, and that a new job is queued (AE2).
  3. Turn search off: check that the settings are off and no engine remains (AE4).
- **Patterns to follow:** `use_settings` and `run_lab` in `tests/e2e.sh`, and the `check_*` style in `tests/e2e_checks.py`.
- **Test scenarios:** the three e2e steps above, plus `check_prom_up search` and a Loki check in step 1.
- **Verification:** `tests/e2e.sh` passes once the user has said the lab is free.

---

## Verification Contract

| Gate | Command | When |
|---|---|---|
| Unit-level lab checks | `tests/lab_test.sh` | Every unit. Needs no running lab. |
| Shell lint | `shellcheck lab lib/*.sh scripts/*.sh tests/*.sh` | Every unit that touches shell. |
| Compose file | `docker compose -f compose.yaml config -q` with each `SEARCH_ENGINE` value | U2, U5. |
| Plugin check | build both images and query `_cat/plugins` in a throwaway container | U2. |
| End to end | `tests/e2e.sh` | After U6, and only after the user confirms the lab is free, because it resets the lab. |

## Definition of Done

- U1 to U6 are implemented, and `tests/lab_test.sh` and `shellcheck` pass.
- A lab with `SEARCH_ENGINE` empty starts exactly as before: no new containers, no failed Prometheus target, no search settings touched.
- Both engines build and run natively on the host with `analysis-icu`, and the exporter image is pinned by tag and digest.
- A second start with unchanged settings leaves Mattermost's search settings alone (AE3).
- The README documents turning search on, switching, turning it off, and the supported versions.
- `tests/e2e.sh` has been run with the user's go-ahead, or the commit message says it hasn't run and why.
