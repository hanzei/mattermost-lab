---
title: HTTPS at the Load Balancer - Plan
type: feat
date: 2026-11-26
topic: https-at-load-balancer
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# HTTPS at the Load Balancer - Plan

## Goal Capsule

- **Objective:** An engineer using the lab reaches Mattermost over HTTPS terminated at the load balancer, the way the golden path tells customers to run it, and the lab's steady traffic goes through TLS as well.
- **Means:** The stock nginx container terminates TLS with a self-signed certificate the lab creates (KTD1, KTD3). Every other connection in the lab stays as it is.
- **Product authority:** The repo owner, who is also the lab's first user. Product behavior is owned by the Requirements; implementation mechanism by the Key Technical Decisions.
- **Open blockers:** None.
- **Execution profile:** One delivery, committed straight to `master` in this repo, one Conventional Commit per unit or one for the whole change. No Parthenon change is needed.
- **Stop conditions:** Stop and return to the repo owner if the pinned nginx image cannot create the certificate, or if the load generator rejects the lab's certificate even with `SSL_CERT_FILE` set (KTD4). Either would reopen the certificate decision.
- **Who finishes:** `ce-work` or the repo owner implements. The e2e run needs a Mattermost license and about 30 minutes; the browser check in the Verification Contract needs a person.

---

## Product Contract

Product Contract preservation: unchanged, except that the Outstanding Questions are all answered by KTD3–KTD7 and were removed, and Sources gained the load generator and Parthenon site URL findings.

### Summary

nginx serves Mattermost over HTTPS on `MATTERMOST_PORT` with the golden-path TLS settings, minus HSTS. The certificate is self-signed, created by the lab on first start and kept until reset. A second local port redirects plain HTTP to HTTPS. The site URL, the steady load and the e2e checks all use HTTPS and verify the lab's certificate.

### Problem Frame

The lab exists to run Mattermost the way we tell customers to install it. Customers always terminate TLS at the load balancer, but the lab serves plain HTTP on `http://localhost:18065`. So the HTTPS half of the golden path never runs in the lab: nginx's TLS settings, an `https://` site URL, websockets over `wss://`, and real traffic through TLS.

Nothing is blocked today; browsers already treat `http://localhost` as a secure context. The value is fidelity: the lab should look like a customer install, not like a dev server.

### Key Decisions

- **Only the browser-to-nginx connection gets TLS.** That is the connection the HA docs encrypt at the load balancer. Governs R1, R10. (session-settled: user-directed — chosen over TLS from nginx to the app nodes, TLS from Mattermost to Postgres, and TLS end to end: the goal is matching the golden path, which terminates TLS at the load balancer.)
- **The lab creates a self-signed certificate.** It needs no host tool and no change to the host trust store, so Docker stays the only host prerequisite. Governs R5, R6. (session-settled: user-approved — chosen over a lab-made CA plus certificate and over a bring-your-own-certificate setting: simplest option that keeps verification on inside the lab.)
- **HTTPS is always on, plus a plain-HTTP redirect port.** One way in, as on the golden path, with the docs' port 80 redirect reproduced on a second local port. Governs R1, R3, R7. (session-settled: user-directed — chosen over HTTPS only with no redirect and over an HTTPS on/off setting: matches the docs' two server blocks without http/https branches in the lab.)
- **No HSTS header.** HSTS applies to the whole `localhost` host name, so a browser that trusts the lab's certificate would force HTTPS on every local dev server for two years. Governs R2. (session-settled: user-approved — chosen over sending HSTS as the docs do and over a short max-age: the side effect lands on the engineer's other work.)
- **nginx stays a stock container.** This plan follows the foundation's decision that only app nodes are golden-path machines, so Parthenon's own nginx TLS path (`tls_mode: provided`) is not exercised. See `docs/plans/2026-11-26-1146-feat-golden-path-foundation-plan.md`.

### Requirements

**HTTPS entry point**

- R1. nginx serves Mattermost on `MATTERMOST_PORT` over HTTPS only, with websockets over `wss://`.
- R2. nginx's TLS settings match the default (`compatible`) profile of Parthenon's nginx template, `roles/nginx/templates/mattermost.conf.j2` in `mm-tomreeve/implement`, except that no `Strict-Transport-Security` header is sent.
- R3. A second published port, bound to 127.0.0.1 and set by a new setting with a default, answers plain HTTP with a permanent redirect to the same path on `https://localhost:<MATTERMOST_PORT>`.
- R4. Mattermost's site URL is `https://localhost:<MATTERMOST_PORT>`.

**Certificate**

- R5. On the first start of a fresh lab, the lab creates a self-signed certificate valid for both `localhost` and `nginx`, and keeps it until `./lab reset`. Creating it needs nothing on the host beyond Docker. *(Changed after implementation; see Changes after implementation.)*
- R6. The steady load and every e2e check that goes through nginx use HTTPS and `wss://`, and verify nginx's certificate against the lab's certificate.

**Lifecycle and settings**

- R7. Preflight checks that the redirect port is free, like the other published ports, and changing it needs `./lab reset`, like them.
- R8. `./lab start` refuses to start a lab created before HTTPS existed, starts nothing, and tells the user to run `./lab reset`.
- R9. `./lab start` and `./lab status` print the `https://` URL, and the README covers HTTPS, the redirect port, the one-time browser warning per reset, and why HSTS is off.

**Monitoring keeps working**

- R10. Prometheus keeps scraping nginx and every app node, and nginx's request logs keep reaching Loki, after the change.

Key Flows are omitted: the start flow is the foundation's F1 unchanged, apart from the certificate step R5 adds.

### Acceptance Examples

- AE1. **Covers R1, R4.** Given a freshly started lab, when the engineer opens `https://localhost:18065` and accepts the certificate warning, then the web app loads, the browser shows an `https://` origin, and new posts appear live over a `wss://` websocket.
- AE2. **Covers R3.** Given a running lab, when someone requests `http://localhost:<redirect port>/login`, then the response is a permanent redirect to `https://localhost:18065/login`.
- AE3. **Covers R5.** Given a running lab, when the engineer runs `./lab stop` and `./lab start`, then nginx serves the same certificate; after `./lab reset` and `./lab start`, it serves a new one. *(Changed after implementation; see Changes after implementation.)*
- AE4. **Covers R6.** Given a freshly started lab, when the steady load runs, then nginx's request logs show its requests with scheme `https`, and the load runs with certificate verification on.
- AE5. **Covers R8.** Given a lab created before this change, when the engineer runs `./lab start`, then no container starts and the message says to run `./lab reset`.
- AE6. **Covers R2.** Given a running lab, when a client connects with TLS 1.2, with TLS 1.3, and with HTTP/2, then each succeeds, and no response carries a `Strict-Transport-Security` header.

### Scope Boundaries

- TLS from nginx to the app nodes, and from Mattermost to Postgres.
- HTTPS for the Grafana and Prometheus pages.
- A lab-made CA, a bring-your-own-certificate setting, or anything that trusts the certificate on the host. *(Changed after implementation; see Changes after implementation.)*
- Running nginx as a Parthenon-installed node to exercise Parthenon's `tls_mode: provided` path.
- Reaching the lab from other devices or under a real host name.
- Migrating an existing lab to HTTPS in place; R8 asks for a reset instead.
- New dashboards. nginx's request logs already record the scheme and protocol.

Considered and not built:

- **Certificate renewal or an expiry warning.** The certificate is valid for 825 days (KTD3) and labs are reset far more often. Revisit if someone reports a lab running that long.
- **Regenerating the certificate while the lab runs.** If someone deletes `.lab/tls` by hand, the next start makes a new certificate and reloads nginx, but the running load keeps the old one until it restarts. `./lab reset` is the supported way to get a new certificate.

### Sources / Research

- Parthenon nginx template: `roles/nginx/templates/mattermost.conf.j2` in `mm-tomreeve/implement` at the pinned `PARTHENON_REF` (redirect at line 70, HTTP/2 at 75-81, protocols at 88-92, ciphers at 93, session settings at 95-97, HSTS at 99).
- Parthenon enables its own TLS only for its nginx component (`roles/common/tasks/wiring.yml:56`) and never sets Mattermost's `ConnectionSecurity` or `TLSCertFile`. The lab installs only the `mattermost` component (`config/parthenon/answers.yml.tmpl:5`).
- Parthenon uses `mattermost_site_url` only to write `SiteURL` (`roles/mattermost/templates/config-overrides.yml.j2:8`), to check that string after install (`roles/mattermost/tasks/verify.yml:161-163`), and in its install report, which today flags an `http://` site URL as a medium risk (`roles/report/templates/risks.yml.j2:9-10`). No health check requests the site URL, so an `https://` value does not affect the install.
- Load generator: mattermost-load-test-ng v1.33.0 (`568b1af`, pinned in `images/loadtest/Dockerfile`) builds its HTTP transport with no `TLSClientConfig` (`api/agent.go:376-389`, `cmd/ltagent/init.go:39`), and its websocket client uses `websocket.DefaultDialer` (`loadtest/user/websocket/client.go:48`). No `InsecureSkipVerify` or `RootCAs` appears in non-test code, so Go's system roots apply and `SSL_CERT_FILE` controls them. The transport does not force HTTP/2, so the load speaks HTTP/1.1 over TLS.
- Today's plain-HTTP surfaces: `config/nginx/nginx.conf:69` (listen 80), `compose.yaml:71-72` (published port), `config/parthenon/answers.yml.tmpl:21` (site URL), `config/loadtest/config.json:3-4` (`http://nginx`, `ws://nginx`), `lib/seed.sh:35` (rewrites those URLs for `ltagent init`), `tests/e2e_checks.py:187-191` (`check_login_through_nginx`).
- nginx already sends `X-Forwarded-Proto $scheme` to the app nodes and logs `$scheme` and `$server_protocol` (`config/nginx/nginx.conf:43-44`).
- Untouched by this change: stub_status on its own listener (`config/nginx/nginx.conf:61`, scraped via `compose.yaml:84`), sample-data seeding against node 1 directly (`lib/seed.sh:34-42`), node wait loops and the cluster check.
- Foundation plan: `docs/plans/2026-11-26-1146-feat-golden-path-foundation-plan.md`.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **nginx listens for TLS on container port 443, and the redirect server takes container port 80.** Inside the lab network `https://nginx` and `wss://nginx` then need no port, so `config/loadtest/config.json` and the e2e checks change only their scheme. `compose.yaml` maps `127.0.0.1:${MATTERMOST_PORT}:443` and `127.0.0.1:${MATTERMOST_HTTP_PORT}:80`. `reuseport` moves to the 443 listener. Governs R1, R3.
- KTD2. **The redirect server block is rendered, not committed.** Its target needs `MATTERMOST_PORT`, which nginx cannot learn from a request on the redirect port. `render_files` writes `.lab/nginx/redirect.conf` with `write_file`, and `config/nginx/nginx.conf` includes it the way it includes `upstreams.conf`. The target is `https://localhost:${MATTERMOST_PORT}$request_uri`, not the docs' `https://$host$request_uri`, which would point at port 443. Governs R3.
- KTD3. **The certificate is a P-256 key and a self-signed certificate, valid 825 days, for `localhost` and `nginx`, stored as `.lab/tls/lab.crt` and `.lab/tls/lab.key`.** It is created with the `nginx` service's own image through `compose run --rm --no-deps --entrypoint openssl`, so the image pin stays in one place. It runs as the host user, so reset can delete the files without a helper container. It is created only when the files are missing, before `compose up`, because nginx restart-loops without its certificate. `cmd_reset` deletes `.lab/tls`. 825 days is the longest validity macOS accepts for a TLS server certificate. P-256 keeps handshakes cheap under the load generator's 1-second handshake timeout. Governs R5. (session-settled: user-approved — chosen over a lab-made CA plus certificate and over a bring-your-own-certificate setting: simplest option that keeps verification on inside the lab.) *(Changed after implementation; see Changes after implementation.)*
- KTD4. **Clients trust the certificate by file, with verification on.** The `loadtest` service mounts `.lab/tls` read-only and sets `SSL_CERT_FILE` to the certificate. The e2e container already sees the repo at `/repo`, so the checks that go through nginx build an SSL context from `/repo/.lab/tls/lab.crt` inside each check, not at module load, so one missing file can't break unrelated checks. Governs R6.
- KTD5. **A lab is pre-HTTPS when `.lab/state.env` exists but has no `MATTERMOST_HTTP_PORT` line.** `check_state` already runs in preflight before anything starts, and it deliberately skips settings an older lab never recorded (`lib/settings.sh:58-59`). So this needs its own check there, placed before the generic comparison. The new setting doubles as the marker, so no separate marker line is added. Governs R8.
- KTD6. **The TLS directives are copied from Parthenon's `compatible` profile, with a comment naming the source file and pinned ref.** That means TLS 1.2 and 1.3, the cipher list, session timeout, session cache and tickets off, and `http2 on;`, which the pinned `nginx:1.30.8` supports. The HSTS line is left out, with a comment saying why. Governs R2.
- KTD7. **The redirect port is a new setting, `MATTERMOST_HTTP_PORT`, default 18080, handled exactly like the other ports.** That means a commented default in `lab.env.example`, the export and port validation in `lib/settings.sh`, an entry in `RESET_REQUIRED_SETTINGS`, and `check_ports` probing it with `nginx` as its service. Governs R3, R7.

### High-Level Technical Design

Connections after the change. Only the edges marked TLS are new; everything else keeps its current scheme.

```mermaid
flowchart TB
  Browser[Browser on host] -->|"TLS, 127.0.0.1:MATTERMOST_PORT"| N443[nginx :443]
  Browser -->|"plain HTTP, 127.0.0.1:MATTERMOST_HTTP_PORT"| N80[nginx :80 redirect]
  N80 -->|"301 to https://localhost:MATTERMOST_PORT"| Browser
  Load[loadtest] -->|"TLS, https://nginx, wss://nginx"| N443
  E2E[e2e checks] -->|"TLS, https://nginx"| N443
  N443 -->|plain HTTP| Nodes[app nodes :8065]
  Cert[".lab/tls/lab.crt"] -.->|serves| N443
  Cert -.->|SSL_CERT_FILE| Load
  Cert -.->|cafile| E2E
  Exporter[nginx-exporter] -->|"plain HTTP :8080 stub_status"| N8080[nginx :8080]
```

### Assumptions

- Python's default SSL context (with `VERIFY_X509_STRICT`) accepts a self-signed certificate from `openssl req -x509` carrying both DNS names. The repo research confirmed this with Python 3.13 and the pinned nginx image's openssl 3.5.

---

## Implementation Units

### U1. Redirect-port setting and the pre-HTTPS refusal

**Goal:** Add `MATTERMOST_HTTP_PORT` as a reset-required, preflight-checked port, and refuse to start a lab created before it existed.

**Requirements:** R7, R8; KTD5, KTD7.

**Dependencies:** None.

**Files:**
- `lab.env.example`
- `lib/settings.sh`
- `lib/preflight.sh`
- `tests/lab_test.sh`

**Approach:**
1. Add the commented default to the host ports block of `lab.env.example`; its header already says any `*_PORT` change needs a reset.
2. In `lib/settings.sh`, export the new variable, add it to the port validation loop and to `RESET_REQUIRED_SETTINGS`.
3. In `check_state`, before the per-setting loop, stop with a message that the lab was created before HTTPS and needs `./lab reset` when the state file has no `MATTERMOST_HTTP_PORT` line (KTD5).
4. In `check_ports`, add the new name and map it to the `nginx` service.
5. In `tests/lab_test.sh`, make `new_lab` reserve a fourth free port and write it to `lab.env`, and make `seed_state` write the new line so existing cases keep testing what they test today.

**Patterns to follow:** The existing port settings in `lib/settings.sh:14` and `:26-30`, `check_ports` in `lib/preflight.sh:44-57`, and the "port in use" and "changed version" cases in `tests/lab_test.sh`.

**Test scenarios:**
- Covers AE5. A state file in the old shape, with the eight current lines and no `MATTERMOST_HTTP_PORT`: start fails, the output says to run `./lab reset`, and no `up -d` call is logged.
- A state file that has the new line and a changed `MATTERMOST_VERSION`: start fails naming `MATTERMOST_VERSION`, not the pre-HTTPS message.
- A changed `MATTERMOST_HTTP_PORT` against a recorded state: start fails naming `MATTERMOST_HTTP_PORT`.
- The redirect port is held by a listener: start fails and the output names both the port and `MATTERMOST_HTTP_PORT`.
- `MATTERMOST_HTTP_PORT=abc`: start fails with the existing invalid-port message naming the setting.
- A fresh lab with no state file: start proceeds, and the written state file contains the `MATTERMOST_HTTP_PORT` line.

**Verification:** `tests/lab_test.sh` passes with the new cases, and the existing cases pass unchanged in intent.

### U2. Create and keep the certificate

**Goal:** The lab creates the self-signed certificate on the first start of a fresh lab, reuses it on later starts, and deletes it on reset.

**Requirements:** R5; KTD3.

**Dependencies:** None.

**Files:**
- `lib/lifecycle.sh`
- `compose.yaml`
- `tests/lab_test.sh`

**Approach:**
1. Add a step to the "Preparing files and images" phase of `cmd_start`, before `compose up`. When `.lab/tls/lab.crt` or `.lab/tls/lab.key` is missing, create `.lab/tls` on the host and run openssl through `compose run --rm --no-deps --user <host uid:gid> --entrypoint openssl nginx` with `.lab/tls` mounted, per KTD3.
2. Mount `./.lab/tls` read-only into the `nginx` service.
3. In `cmd_reset`, delete `.lab/tls` along with `state.env` and the logs.

**Patterns to follow:** The `compose run --rm --no-deps --entrypoint` call in `lib/seed.sh:34-37`, `phase_start`/`phase_end` in `cmd_start`, and the cleanup list in `cmd_reset` (`lib/lifecycle.sh:70-80`).

**Test scenarios:**
- First start of a fresh lab: the fake docker log shows exactly one openssl `compose run`, and it comes before `up -d`.
- Start with `.lab/tls/lab.crt` and `.lab/tls/lab.key` already present: no openssl call is logged.
- Start with only the certificate present (key missing): openssl runs again.
- `./lab reset`: `.lab/tls` no longer exists afterwards.

**Verification:** `tests/lab_test.sh` passes. On a real start, `.lab/tls` holds a host-owned certificate with both DNS names, and a key readable only by the owner.

### U3. nginx serves HTTPS and the redirect

**Goal:** nginx terminates TLS on container port 443 with the golden-path settings and answers plain HTTP on container port 80 with the redirect.

**Requirements:** R1, R2, R3, R10; KTD1, KTD2, KTD6.

**Dependencies:** U1 (the port setting), U2 (the certificate nginx needs to start).

**Files:**
- `config/nginx/nginx.conf`
- `lib/render.sh`
- `compose.yaml`
- `tests/lab_test.sh`

**Approach:**
1. In `config/nginx/nginx.conf`, change the main server to `listen 443 ssl reuseport;`, point it at the mounted certificate and key, and add the TLS directives from KTD6 with the source comment and the no-HSTS comment.
2. Include `/etc/nginx/lab/redirect.conf` next to the existing `upstreams.conf` include.
3. In `lib/render.sh`, render `redirect.conf` with the usual generated-file header: a server on port 80 that returns 301 to the target in KTD2.
4. In `compose.yaml`, change the nginx port mappings per KTD1.
5. Leave the stub_status server on 8080 as it is (R10).

**Patterns to follow:** `render_upstreams` and `write_file` in `lib/render.sh`, and the upstreams include in `config/nginx/nginx.conf:20`.

**Test scenarios:**
- A rendered lab with `MATTERMOST_PORT=18065`: `.lab/nginx/redirect.conf` contains a `listen 80` server and the exact line returning 301 to `https://localhost:18065$request_uri`.
- A rendered lab with a non-default `MATTERMOST_PORT`: the redirect target uses that port.

**Verification:** `tests/lab_test.sh` passes, and on a real lab `nginx -t` inside the container succeeds. The behavior is proven end to end by U4's e2e checks.

### U4. Clients and checks use HTTPS

**Goal:** The site URL, the steady load and the e2e checks that go through nginx move to HTTPS with verification on, and the e2e run covers the new acceptance examples.

**Requirements:** R4, R6, R10; KTD4.

**Dependencies:** U2, U3.

**Files:**
- `config/parthenon/answers.yml.tmpl`
- `config/loadtest/config.json`
- `compose.yaml`
- `lib/seed.sh`
- `tests/e2e_checks.py`
- `tests/e2e.sh`

**Approach:**
1. Change `mattermost_site_url` to `https://localhost:@MATTERMOST_PORT@`.
2. Change the load config's URLs to `https://nginx` and `wss://nginx`.
3. Mount `.lab/tls` read-only into `loadtest` and set `SSL_CERT_FILE` (KTD4).
4. Update the two sed patterns in `lib/seed.sh:35` so `ltagent init` still rewrites the URLs to plain HTTP on node 1.
5. In `tests/e2e_checks.py`, give `http()` an optional SSL context. Move `check_login_through_nginx` to `https://nginx` with the lab certificate, and add the new checks listed below.
6. In `tests/e2e.sh`, pass `MATTERMOST_PORT` into the check container, call the new checks, and compare a checksum of `.lab/tls/lab.crt` across the existing stop/start and reset sections.

**Patterns to follow:** The `check_<name>` functions and `CHECKS` registry in `tests/e2e_checks.py`, the `retry()` wrapper for checks that wait on data, `check_loki` with expected substrings, and the `check`/`http_check` helpers and existing stop/start and reset sections in `tests/e2e.sh`.

**Test scenarios:**
- Login through `https://nginx` with the lab certificate as the only trust anchor succeeds.
- Login through `https://nginx` with Python's default trust store fails certificate verification, which proves the check really verifies.
- Covers AE2. A request to `http://nginx/login` on port 80, without following redirects, returns 301 with `Location: https://localhost:<MATTERMOST_PORT>/login`.
- Covers AE6. A TLS 1.2-only handshake and a TLS 1.3-only handshake to `nginx:443` both succeed against the lab certificate.
- Covers AE6. A handshake offering ALPN `h2` selects `h2`.
- Covers AE6. A response from `https://nginx/` carries no `Strict-Transport-Security` header.
- Covers AE3. The certificate checksum is the same after `./lab stop` and `./lab start`, and different after `./lab reset` and `./lab start`.
- Covers AE4. Loki has nginx log lines containing `"scheme":"https"` once the load runs, and the existing Mattermost request-traffic checks still pass, which shows the load verified the certificate and got through.
- The existing Prometheus target, Loki and websocket-traffic checks still pass unchanged (R10).

**Verification:** `tests/e2e.sh` passes against a real lab. `shellcheck` is clean.

### U5. Printed URLs and README

**Goal:** The lab prints the HTTPS URL, and the README explains HTTPS, the redirect port, the browser warning and the missing HSTS header.

**Requirements:** R9.

**Dependencies:** U1, U3.

**Files:**
- `lib/lifecycle.sh`
- `README.md`

**Approach:**
1. In `print_access`, change the Mattermost line to `https://localhost:${MATTERMOST_PORT}` and add a line for the redirect port. Grafana and Prometheus stay `http://`.
2. In the README, update the quick start table and add `MATTERMOST_HTTP_PORT` to the settings table. In "How a start works", add the certificate step and say it is kept until reset. In Troubleshooting, add the browser warning after each reset and why HSTS is off.
3. Note in the README that a lab created before this change needs `./lab reset`.

**Patterns to follow:** The existing README tables and the troubleshooting bullet style.

**Test expectation:** none, because this is output text and documentation. The start and status output is covered by U1's fresh-lab case still passing.

**Verification:** `./lab status` on a running lab shows the `https://` URL and the redirect port, and the README's settings table lists every setting in `lab.env.example`.

---

## Verification Contract

| Gate | Command or check | Proves |
|---|---|---|
| Shell lint | `shellcheck lab lib/*.sh scripts/*.sh tests/*.sh` | No new shellcheck findings |
| Fast tests | `tests/lab_test.sh` | U1, U2, U3 behavior without Docker (AE5, the certificate made once and kept, the rendered redirect) |
| Acceptance run | `tests/e2e.sh` with a license in `license/` (about 30 minutes, needs internet) | U3 and U4 against a real lab: AE2, AE3, AE4, AE6, R10 |
| Browser check (manual) | Open `https://localhost:18065`, accept the warning, log in, post from a second session | AE1: `https://` origin and live posts over `wss://` |

## Definition of Done

- All four gates in the Verification Contract pass. If the e2e run can't be done, for example because no license is available, say so explicitly rather than reporting done.
- Every requirement R1–R10 is met, and each acceptance example is covered by a passing check or the manual browser check.
- `lab.env.example`, the README settings table and `RESET_REQUIRED_SETTINGS` agree on the new setting.
- No HSTS header anywhere in `config/nginx/nginx.conf`, and the comment saying why is present.
- No leftover experimental code, unused helpers or commented-out blocks from abandoned approaches remain in the diff.

---

## Changes after implementation

On 2026-12-15, after the plan was implemented (5576652) and the browser warning showed up in use, the repo owner asked for a way to trust the certificate on the host so that nobody has to accept the warning. Implemented in 1f0adaf. It changes R5, AE3, KTD3 and one scope boundary:

- **The certificate is an end certificate.** It carries `basicConstraints=critical,CA:FALSE` and `keyUsage=critical,digitalSignature`. `openssl req -x509` makes a CA by default, and trusting a CA would let anyone holding `lab.key` issue certificates the browser accepts for any site. An end certificate vouches for `localhost` and `nginx` and nothing else. Python's strict verification and Go both accept it as its own trust anchor. The e2e check "The certificate is not a CA" covers it.
- **The certificate survives `./lab reset`** (replaces R5's "keeps it until `./lab reset`" and AE3's "it serves a new one"). It lives in `.cache/tls/`, which reset keeps like the downloads, instead of `.lab/tls/`, so a browser that trusts it once keeps trusting it. To get a new one, delete `.cache/tls/` and start the lab. The e2e check "Reset brings a new certificate" became "The certificate survives a reset".
- **`./lab trust` trusts it on the host, opt-in** (reverses the scope boundary). On macOS it adds the certificate to the login keychain, trusted for TLS only, and macOS asks for the user's password. Elsewhere it prints the steps; the README covers Firefox and Linux browsers. `./lab start` never touches the trust store, so Docker stays the only host prerequisite.

HSTS stays off: trusting the certificate doesn't change the reason in R2.
