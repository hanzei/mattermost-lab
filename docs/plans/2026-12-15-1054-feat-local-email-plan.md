---
title: Local Email for the Lab - Plan
type: feat
date: 2026-12-15
topic: local-email
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# Local Email for the Lab - Plan

## Goal Capsule

- **Objective:** An engineer using the lab can open every email Mattermost sends (invites, password resets, notification mail) in a local web inbox, and none of it leaves their machine.
- **Means:** an Inbucket container on the lab network, with SMTP set on the cluster by `mmctl` on every `./lab start` (KTD1, KTD3).
- **Product authority:** the Product Contract below. Testing against a real SMTP relay is not in scope.
- **Execution profile:** one PR, committed straight to `master` if the user prefers (the repo allows it). Units U1 to U4 in order.
- **Stop conditions:** stop and ask if Inbucket 3.2.0 cannot run on the lab network, or if `mmctl config set` cannot set an `EmailSettings` key on the installed Mattermost version.
- **Open blockers:** none.
- **Finishing:** the executor implements and runs `tests/lab_test.sh`; `tests/e2e.sh` resets the user's lab, so it runs only after the user says the lab is free.

---

## Product Contract

Product Contract preservation: changed only in Outstanding Questions. All five Deferred to Planning questions are answered in the Planning Contract (KTD1 to KTD5) and removed here. Requirements, Key Decisions and Acceptance Examples are unchanged.

### Summary

Add an Inbucket mail catcher to the lab and point every Mattermost node at it as its SMTP server. `./lab start` and `./lab status` print the address of its web inbox next to the lab's other URLs.

### Problem Frame

The lab installs Mattermost the way customers do, but it has no SMTP configured, so Mattermost sends no email at all. Invites, password resets and email notifications are part of what a real install does, and an engineer evaluating the lab cannot see any of them. The Notification Health and performance dashboards in Grafana already have email panels, and today they stay empty.

### Key Decisions

- **A local catcher, not a real relay.** The lab is for looking at what Mattermost sends, not for testing delivery through a provider. This departs from the golden path on purpose: customers configure a real relay. Governs R1. (session-settled: user-directed — chosen over pointing Mattermost at a real SMTP relay and over a load-focused setup: the goal is to see the mails.)
- **Inbucket, the catcher the Mattermost repo's own dev setup uses.** Mattermost engineers, the lab's audience, already know it, and the monorepo's compose files give a known-good setup to copy. Mailpit has a nicer UI but nothing here needs it. Governs R2. (session-settled: user-approved — chosen over Mailpit: matches the Mattermost repo's tooling, and Inbucket is maintained.)
- **The load's notification mail is not turned off.** Turning off email notifications would hide the notification mail the user wants to see; the inbox's retention limit keeps the volume bounded instead. Governs R6. (session-settled: user-approved — chosen over turning off email notifications for the load.)

### Requirements

**Mail catcher**

- R1. Every email that any app node sends is delivered to the lab's mail catcher on the lab network; nothing is sent outside the machine.
- R2. The catcher is Inbucket, with its image pinned by digest like the lab's other images.
- R3. Its web inbox is reachable from the host on a localhost port, bound to 127.0.0.1 and set in `lab.env` like the lab's other ports.
- R4. `./lab start`, `./lab status` and the README list the inbox's URL with the lab's other URLs.

**Mattermost configuration**

- R5. Every app node has SMTP and email notifications turned on, pointed at the catcher, so invites, password resets and email notifications go out with no System Console changes.
- R6. Email notifications triggered by the steady load are sent like any other mail.
- R7. A lab that already exists gets email on its next `./lab start`, without `./lab reset`.

### Acceptance Examples

- AE1. **Covers R1, R5.** Given a lab started fresh, when sysadmin sends an invite to `someone@example.com` from Mattermost, then the invite appears in the inbox at the printed URL.
- AE2. **Covers R5.** Given a running lab, when a user asks for a password reset on the login page, then the reset email appears in the inbox.
- AE3. **Covers R7.** Given a lab created before this change, when the user runs `./lab start`, then email works on every node and the lab does not ask for a reset.

### Scope Boundaries

- Testing delivery through a real SMTP relay or provider.
- POP3 access to the catcher; the web inbox is enough.
- Changing the load generator to send more or less email than it does today.
- An alert or dashboard for the catcher itself.
- Considered and not built: keeping a user's System Console SMTP edits across starts. KTD3 re-applies the lab's values on every start, which the README states. Revisit if engineers start pointing the lab at real relays from the Console.
- Considered and not built: a lower mailbox cap or a memory limit for Inbucket. The image's defaults bound the load's mail (KTD2). Revisit if the inbox volume grows past a few hundred MB in practice.

### Sources / Research

- Mattermost monorepo `server/build/docker-compose.common.yml` (the `inbucket` service: SMTP on 10025, web on 9001) and `server/docker-compose.yaml`. Those are paths in that repo, not this one.
- Inbucket v3.2.0 release (2026-10-10) and its `doc/config.md`; the image index digest is `sha256:48063d73be66889d95c43a6ee18ed5db08e3ad01196d8f7aa1e7f1e6e4625d93`.
- `lib/seed.sh` `finish_start` and `create_token`: where post-install config is set with `mmctl --local config set`.
- `lib/settings.sh` `RESET_REQUIRED_SETTINGS` and `check_state`, `lib/preflight.sh` port checks, `lib/lifecycle.sh` `STOCK_SERVICES` and `print_access`.
- `config/grafana/dashboards/mattermost/mattermost-notification-health.json`: the Email Notifications panel that will start showing data.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Apply the email settings with `mmctl` through node 1 on every `./lab start`, not through Parthenon's answers.** Parthenon's `mattermost_config_overrides` reach a node only when it is installed, so they cannot give an existing lab email (R7). Config lives in the database, so one write reaches every node, and Mattermost skips the write when nothing changed, so re-running it is harmless. One mechanism means one place for the values. Trade-off: an SMTP change made in the System Console is undone on the next start (see Scope Boundaries). (session-settled: user-approved — chosen over applying only while no SMTP server is set: one simple rule, and a broken value never sticks.)
- KTD2. **Inbucket 3.2.0 pinned by digest, its mail on a named volume, image retention defaults kept.** 3.2.0 is the current release; the monorepo's 3.1.1 is a year older. The image already stores mail under `/storage` with 72h retention and 300 messages per mailbox, which bounds the load's mail without extra settings. A named volume keeps mail across `./lab stop` and is deleted by `./lab reset` with the lab's other volumes. Covers R2, R6.
- KTD3. **Use the monorepo's ports inside the network (SMTP 10025, web 9001) and host port 19001 for the inbox.** Matching the monorepo makes the setup familiar; 19001 follows the lab's `1xxxx` host ports. Set `INBUCKET_WEB_ADDR` and `INBUCKET_SMTP_ADDR` explicitly, since the image's built-in healthcheck reads `INBUCKET_WEB_ADDR`. Covers R3.
- KTD4. **`INBUCKET_PORT` joins `RESET_REQUIRED_SETTINGS` like the other ports, with no special case.** `check_state` skips a setting a lab never recorded, so an existing lab starts without a reset and records the value (AE3). Do not copy the `MATTERMOST_HTTP_PORT` special case, which forces a reset on purpose. Covers R3, R7.
- KTD5. **Set `ServiceSettings.EnableEmailInvitations=true` along with the SMTP settings.** It can default to false on a fresh install, which would refuse the invite in AE1. Covers R5.

### High-Level Technical Design

```mermaid
flowchart TB
  N1[app node 1] -->|SMTP inbucket:10025| I[inbucket]
  N2[app node 2..n] -->|SMTP inbucket:10025| I
  I --> V[(inbucket-data volume)]
  H[host browser] -->|127.0.0.1:INBUCKET_PORT -> 9001| I
  S[./lab start: finish_start] -->|mmctl --local config set on node 1| DB[(config in Postgres)]
  DB -.->|reloaded by every node| N1
  DB -.-> N2
```

### Assumptions

- The lab's Mattermost version accepts `mmctl config set` for each `EmailSettings` key used in U2; Mattermost 12.2.0 does.
- The e2e checks run on the lab network and can reach `http://inbucket:9001`, the way they already reach `nginx`.

---

## Implementation Units

### U1. Inbucket service and its port setting

**Goal:** `./lab start` runs Inbucket on the lab network, with its web inbox on `127.0.0.1:${INBUCKET_PORT}`.

**Requirements:** R1, R2, R3, R6; KTD2, KTD3, KTD4.

**Dependencies:** none.

**Files:**
- `compose.yaml`
- `lab.env.example`
- `lib/settings.sh`
- `lib/preflight.sh`
- `lib/lifecycle.sh`
- `tests/lab_test.sh`

**Approach:**
1. Add an `inbucket` service to `compose.yaml` beside the other stock services: digest-pinned image (KTD2), `hostname: inbucket`, `networks: [lab]`, `restart: unless-stopped`, the two `INBUCKET_*_ADDR` variables (KTD3), the `inbucket-data` named volume on `/storage`, and a `127.0.0.1` port binding to 9001. POP3 stays unpublished.
2. Add `INBUCKET_PORT=19001` to `lab.env.example` under the host ports.
3. In `lib/settings.sh`, add `INBUCKET_PORT` to `RESET_REQUIRED_SETTINGS`, the exported variables and the port validation loop.
4. In `lib/preflight.sh`, add `INBUCKET_PORT` to the free-port check and map it to the `inbucket` service.
5. Add `inbucket` to `STOCK_SERVICES` in `lib/lifecycle.sh`; without it `./lab start` never starts the service.

**Patterns to follow:** the `grafana` and `prometheus` services in `compose.yaml`; how `GRAFANA_PORT` runs through `lib/settings.sh` and `lib/preflight.sh`.

**Test scenarios:** (`tests/lab_test.sh` exercises `./lab` with Docker stubbed, so it catches setting and preflight logic, not whether the container runs; U4 covers that.)
- `new_lab` reserves one more free port and sets `INBUCKET_PORT` to it; existing scenarios still pass.
- Covers AE3. A lab whose recorded state has no `INBUCKET_PORT` line starts without asking for a reset, and the state then records `INBUCKET_PORT`.
- A changed `INBUCKET_PORT` on a lab that recorded one is refused with the reset message, like `GRAFANA_PORT`.
- With `INBUCKET_PORT` in use by another listener, preflight fails and names `INBUCKET_PORT`.

**Verification:** `./lab start` lists `inbucket` among the running containers, and `http://localhost:19001` serves the Inbucket UI.

### U2. Email settings on every start

**Goal:** every start points the cluster's SMTP at Inbucket and turns on email notifications and invitations.

**Requirements:** R1, R5, R6, R7; KTD1, KTD5.

**Dependencies:** U1.

**Files:**
- `lib/seed.sh`
- `tests/lab_test.sh`

**Approach:**
1. Add a function to `lib/seed.sh` that runs `mmctl --local config set` on node 1 for `EmailSettings.SMTPServer=inbucket`, `EmailSettings.SMTPPort=10025`, `EmailSettings.SendEmailNotifications=true`, `EmailSettings.EnableSMTPAuth=false`, `EmailSettings.ConnectionSecurity=` (empty) and `ServiceSettings.EnableEmailInvitations=true`. It logs to `.lab/logs/email.log` and stops the start with that log on failure.
2. Call it from `finish_start` on every start, in the seeding phase after `create_token` and before `check_cluster`, so the cluster check sees the final config.

**Patterns to follow:** `create_token` in `lib/seed.sh` (`in_first`, `die_with_log`, log under `.lab/logs/`), but without its run-once early return.

**Test scenarios:**
- On a first start, the stubbed calls include `config set EmailSettings.SMTPServer inbucket` and the other five keys.
- Covers AE3. On a second start (token file present), the email `config set` calls run again, while the token is not recreated.
- The email settings are applied before the cluster check, asserted by call order as the existing "turns on personal access tokens before making the token" test does.
- When the stubbed `mmctl` fails on the email step, `./lab start` fails and points at `.lab/logs/email.log`.

**Verification:** on a running lab, `./lab mmctl config get EmailSettings.SMTPServer` prints `"inbucket"` on node 1 (mmctl prints the value as JSON, quotes included), and the same is read on node 2.

### U3. Inbox URL in the output and the README

**Goal:** engineers find the inbox from `./lab start`, `./lab status` and the README.

**Requirements:** R4; KTD1.

**Dependencies:** U1.

**Files:**
- `lib/lifecycle.sh`
- `README.md`
- `tests/lab_test.sh`

**Approach:**
1. Add an `Inbucket  http://localhost:${INBUCKET_PORT}` line to `print_access`, after Prometheus.
2. README: add the inbox to the opening bullet list and the Quick start URL table, add `INBUCKET_PORT` to the ports row of the Settings table, and add to "How a start works" step 6 that every start points SMTP at Inbucket. Add one sentence that SMTP edits in the System Console are reset on the next `./lab start` (KTD1).

**Patterns to follow:** the Grafana and Prometheus lines in `print_access` and in the README tables.

**Test scenarios:**
- `./lab start` output contains `http://localhost:<INBUCKET_PORT>`.
- `./lab status` output contains the same URL.

**Verification:** the README renders the new rows in place, and both commands print the inbox URL.

### U4. End-to-end check that mail arrives

**Goal:** the e2e suite proves that a real lab delivers Mattermost's mail to Inbucket from every node's config.

**Requirements:** R1, R5; AE2.

**Dependencies:** U1, U2.

**Files:**
- `tests/e2e_checks.py`
- `tests/e2e.sh`

**Approach:**
1. Add a check to `tests/e2e_checks.py` that asks for a password reset for `user-1@sample.mattermost.com` through nginx (no login needed), then polls Inbucket's REST API at `http://inbucket:9001/api/v1/mailbox/user-1` with `retry` until a new message whose subject mentions the password reset appears.
2. Register it in `tests/e2e.sh` with the other Python checks, and add a `config_value_on` check that node 2 reads `EmailSettings.SMTPServer` as `inbucket`.

**Patterns to follow:** `check_login_through_nginx` and `retry` in `tests/e2e_checks.py`; the existing `config_value_on` checks in `tests/e2e.sh`.

**Test scenarios:**
- Covers AE2. A password reset request for a sample user leads to a message in that user's Inbucket mailbox within the retry window.
- Node 2 reports `EmailSettings.SMTPServer` = `inbucket`, proving the node 1 write reached the cluster.

**Verification:** `tests/e2e.sh` passes with the new checks on a fresh lab.

---

## Verification Contract

| Command | Proves | When |
|---|---|---|
| `tests/lab_test.sh` | U1, U2, U3: settings, preflight, call order, printed URLs | after each unit |
| `shellcheck lib/*.sh lab tests/*.sh` | the changed shell is clean, if shellcheck is installed | after U1 to U3 |
| `tests/e2e.sh` | U4 and the whole feature on a real lab | once, at the end; it resets the user's lab, so ask first |

Manual check for AE1: send an invite from the System Console or team menu to `someone@example.com` and see it in the inbox at `http://localhost:19001`.

---

## Definition of Done

- R1 to R7 hold, and AE1 to AE3 can be shown on a running lab.
- `tests/lab_test.sh` passes, including the new scenarios in U1 to U3.
- `tests/e2e.sh` passes with U4's checks, or the user has been told it has not run yet because the lab was in use.
- The README describes the inbox, its port and the System Console caveat.
- No leftover code from abandoned approaches remains in the diff.
