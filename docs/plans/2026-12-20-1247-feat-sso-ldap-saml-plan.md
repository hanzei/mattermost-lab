---
title: SSO with LDAP and SAML for the Lab - Plan
type: feat
date: 2026-12-20
topic: sso-ldap-saml
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# SSO with LDAP and SAML for the Lab - Plan

## Goal Capsule

- **Objective:** An engineer using the lab can reproduce LDAP group sync and SAML login problems by changing users, emails and group memberships in a directory and watching how Mattermost reacts, with nothing to set up by hand first.
- **Means:** an OpenLDAP directory behind a current Keycloak, which is both the place to edit the directory and the SAML identity provider (Key Decisions). Mattermost's SSO setup is seeded once per lab by `./lab start` (KTD4).
- **Product authority:** the Product Contract below. OpenID Connect, LDAPS, an AD-compatible directory and other SSO areas are not in active scope.
- **Execution profile:** one PR, or commits straight to `master` (the repo allows both). Units U1 to U5 in order.
- **Stop conditions:** stop and ask if Keycloak cannot come up reliably on every `./lab start` after a stop (R4), if Keycloak cannot write user email and group membership changes through to LDAP (R3), or if the pinned Keycloak or OpenLDAP image has no image the host can run.
- **Open blockers:** none.
- **Finishing:** the executor implements and runs `tests/lab_test.sh` and `shellcheck`. `tests/e2e.sh` resets the user's running lab, so it runs only after the user says the lab is free. The full SAML login in a browser (AE3) is a hand check by the user.

---

## Product Contract

Product Contract preservation: changed: R6, AE1, AE2. Mattermost ties each account to one login method, so one account can't sign in with both LDAP and SAML (KTD7). LDAP group sync also never creates accounts, so the seed logs the `crew` members in once with LDAP to give the linked channel members (KTD9). R6 now gives each seeded user one login method, AE1 checks each method on a different user, and AE2 edits the nested group `crew`. Everything else is unchanged.

### Summary

The lab gains an LDAP directory of about ten users and a few groups, with Keycloak in front of it. Keycloak is where the engineer edits the directory, and it is also Mattermost's SAML identity provider. A fresh lab comes up with LDAP login, SAML login, SAML accounts synced with LDAP, and one LDAP group linked to a team and a channel, ready for a repro.

### Problem Frame

Two kinds of SSO tickets keep coming up: members dropped from an LDAP-synced group after a resync, and SAML users who can't log in after their email changes in the identity provider. Both start with a change in the directory after Mattermost has already synced it. There is no SSO setup to reproduce them with today. The lab has no directory or identity provider, and the engineer has no prepared environment to reuse. Setting up an LDAP server, an IdP and Mattermost's SSO settings by hand for each ticket is enough work that these cases mostly go unreproduced.

### Key Decisions

- **LDAP and SAML only; OpenID Connect is deferred.** Neither of the two target cases needs OpenID. Governs R1, R9. (session-settled: user-directed — chosen over including OpenID in the first cut: no current OpenID case to reproduce.)
- **The Keycloak admin console is the one place to edit users, emails and group members.** Keycloak writes the changes through to LDAP, so LDAP sync and SAML logins both see them. Governs R3. (session-settled: user-directed — chosen over a separate LDAP web editor, LDIF files applied by a lab command, and both a UI and LDIF.)
- **The directory follows the lab's data lifecycle.** Edits are part of the repro, so they survive stop and start, and only `./lab reset` restores the seed data. Governs R4, R5. (session-settled: user-directed — chosen over re-seeding the directory on every start, which would wipe an in-progress repro on restart.)
- **A fresh lab is ready to repro.** LDAP login, SAML login, SAML-LDAP account sync, and one synced group linked to a team and a channel are all set up. Governs R6, R7, R8. (session-settled: user-directed — chosen over setting up only logins, or only the services, and leaving the rest to the System Console.)
- **A small directory with one nested group.** About ten users and a few groups is easy to follow in the Keycloak UI and covers membership and email changes. Governs R2. (session-settled: user-directed — chosen over adding a generated group of a few thousand members to exercise paging, and over a flat directory with no nesting.)
- **Plain LDAP on the lab network.** Both target cases work without TLS, and nothing can fail on certificates. Governs R1. (session-settled: user-directed — chosen over LDAPS and a switchable plain/LDAPS setting.)
- **OpenLDAP is the directory behind Keycloak.** It is small and quick to start, and it covers both cases. Governs R1. (session-settled: user-directed — chosen over Samba AD, which behaves like customers' Active Directory but is heavier and unproven under emulation, and over OpenLDAP seeded with AD-style attribute names.)
- **SAML matches users on a stable ID attribute by default.** This is the setup customers are told to use. To reproduce the email-change lockout, the engineer changes the matching in the System Console. Governs R7.

### Requirements

**Directory and identity provider**

- R1. The lab runs an OpenLDAP directory and a current Keycloak on the lab network. Mattermost reaches the directory over plain LDAP, and it uses Keycloak as its SAML identity provider.
- R2. A fresh directory holds about ten users and a few groups. One group is nested inside another, and every user has a username, an email and a password the README lists.
- R3. Users, emails and group memberships changed in the Keycloak admin console are written to the LDAP directory, so Mattermost's next LDAP sync and the user's next SAML login both see them.
- R4. The directory's contents and Keycloak's setup survive `./lab stop` followed by `./lab start`, and SSO login works after that restart without manual steps.
- R5. `./lab reset` returns the directory and Keycloak to the seed data.

**Mattermost configuration**

- R6. On a fresh lab, every seeded directory user can log in to Mattermost with one method. The `crew` members are already LDAP accounts, and every other seeded user can choose LDAP or SAML, which then owns that account.
- R7. SAML accounts are synced with LDAP, and SAML matches users on a stable ID attribute by default.
- R8. LDAP group sync is on, and one seeded group is linked to a team and a channel with membership sync, so changing that group's members and running a sync changes team and channel membership.
- R9. sysadmin and the load-test users keep email and password login, and the lab's existing seeding and load are unchanged.
- R10. A lab that already exists gets SSO on its next `./lab start`, without `./lab reset`.
- R11. `./lab start` checks that Mattermost's SSO configuration is present. It does not overwrite directory edits made in Keycloak.

**Access**

- R12. The Keycloak admin console is reachable from the host on a localhost port, bound to 127.0.0.1 and set in `lab.env` like the lab's other ports. Mattermost's SAML login reaches Keycloak from the browser on the host.
- R13. `./lab start`, `./lab status` and the README list the Keycloak admin URL and login with the lab's other URLs. The README also lists the seeded directory users and groups.

### Key Flows

- F1. Group resync drops a member
  - **Trigger:** An engineer has a ticket about members dropped from a synced group after a resync.
  - **Steps:** The engineer opens the Keycloak admin console from the printed URL and changes the linked group's members. They run an LDAP sync in Mattermost, then check team and channel membership.
  - **Outcome:** Mattermost's membership reflects the directory change, or shows the bug being reproduced.
  - **Covered by:** R3, R8, R13
- F2. SAML login after an email change
  - **Trigger:** An engineer has a ticket about a SAML user who can't log in after their email changed.
  - **Steps:** A seeded user logs in once with SAML. The engineer changes that user's email in Keycloak, optionally switches SAML matching in the System Console, and logs in again as that user.
  - **Outcome:** The engineer sees how Mattermost handles the changed email under the chosen matching.
  - **Covered by:** R3, R6, R7

### Acceptance Examples

- AE1. **Covers R6.** Given a fresh lab, when one seeded directory user logs in with LDAP and a different seeded user logs in with SAML, then both logins succeed.
- AE2. **Covers R3, R8.** Given a fresh lab, when the engineer removes a user from `crew`, the group nested in the linked group `staff`, in Keycloak and runs an LDAP sync, then that user is no longer a member of the linked channel.
- AE3. **Covers R3, R7.** Given a seeded user who has logged in with SAML, when their email is changed in Keycloak and they log in with SAML again, then they reach the same account, which now shows the new email.
- AE4. **Covers R4, R11.** Given a lab where the engineer changed a user's email in Keycloak, when they run `./lab stop` and then `./lab start`, then the change is still there and SAML login works without manual steps.
- AE5. **Covers R5.** Given a lab with directory edits, when the engineer runs `./lab reset` and starts the lab, then the directory holds the seed data again.
- AE6. **Covers R10.** Given a lab created before this change, when the user runs `./lab start`, then LDAP and SAML login work and the lab does not ask for a reset.

### Success Criteria

- The automated checks cover LDAP login, LDAP group sync and the reachability of Keycloak's SAML endpoint. A full SAML login in a browser is checked by hand once, as the HTTPS work was.

### Scope Boundaries

- OpenID Connect login.
- LDAPS and certificate trust between Mattermost and the directory.
- An AD-compatible directory, or AD-style attribute names.
- Large or generated groups that exercise LDAP paging.
- A separate LDAP editor, or scripted LDIF scenarios applied by a lab command.
- Search, read replicas, Calls and the other foundation follow-ups, which get their own plans.
- Considered and not built: applying later changes to the realm file to labs whose realm already exists. Keycloak imports a realm only once, and re-applying it would overwrite the engineer's edits (R4). `./lab reset` picks up a changed realm. Revisit if the realm needs a fix that existing labs must get.
- Considered and not built: editing nested group structure through Keycloak. Keycloak's write-back of nested groups is reported to be unreliable, and both target cases only edit memberships. The nested group is seeded in LDAP and shown read-only. Revisit if a ticket needs nesting changes.
- Considered and not built: re-applying Mattermost's SSO settings on every start. That would undo System Console changes such as the SAML matching switch in F2 (KTD4).

### Dependencies / Assumptions

- The user's own Enterprise license covers LDAP, SAML and group sync. The lab ships no license.
- Writable LDAP federation works in Keycloak 26.8 for users, emails and group membership. This is unverified, and it is a stop condition.
- CS-Repro-Mattermost reports that its Keycloak needs a restart before SSO works, and that it can fail after frequent restarts. R4 assumes a current Keycloak with persistent data, a fixed hostname and a readiness wait avoids this (KTD3). This is unverified, and it is a stop condition.
- No reusable SSO repro setup exists today, so this work doesn't replace an existing workflow.

### Outstanding Questions

**Deferred to Planning**

None remain. The planning answers are in the Planning Contract: images and persistence (KTD1, KTD2), the browser-facing Keycloak URL and the IdP certificate (KTD3, KTD5), seed names (KTD6), the ID attribute (KTD7) and the start-time check (KTD4).

### Sources / Research

- `docs/plans/2026-11-26-1146-feat-golden-path-foundation-plan.md`, "How This Work Fits Together": the SSO notes on reusing CS-Repro-Mattermost's LDIF files, not copying its Keycloak 18 realm, and including LDAP-synced groups from the start.
- `docs/plans/2026-12-15-1054-feat-local-email-plan.md`: the closest precedent for adding a stock service, a localhost port, and settings applied by `mmctl` on every start (its KTD1, KTD4 and R7).
- `lib/seed.sh` `finish_start`, `seed_sample_data`, `create_token` and `set_email_settings`: post-install config through node 1 with `mmctl --local`, and the existing guards that make seeding run once.
- `lib/settings.sh` `RESET_REQUIRED_SETTINGS` and `check_state`, `lib/preflight.sh` port and license checks, `lib/lifecycle.sh` `STOCK_SERVICES`, `print_access`, `cmd_stop` and `cmd_reset`, `lib/render.sh` `render_nginx_redirect`.
- CS-Repro-Mattermost (https://github.com/coltoneshaw/CS-Repro-Mattermost): its README covers the seeded users and the Keycloak restart problems, and its issues #4 and #14 cover missing synced groups and the Keycloak 18 realm.
- Keycloak releases (26.8.3, 2026-12-15), https://www.keycloak.org/server/containers and https://www.keycloak.org/server/importExport: `start-dev`, the data volume, health on the management port, and "if a realm already exists in the server, the import operation is skipped".
- Mattermost docs: "Configure SAML with Keycloak", "SAML with AD/LDAP sync", "SAML FAQ", "AD/LDAP group synchronization", and the authentication configuration settings. Mattermost API sources `api/v4/source/{ldap,saml,groups}.yaml`.
- https://github.com/vegardit/docker-openldap and https://github.com/symas/containers: maintained OpenLDAP images that seed LDIF only on first init.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **OpenLDAP runs from a maintained multi-arch image, seeded only on an empty volume.** Use `vegardit/openldap` (OpenLDAP 2.6), pinned by tag and index digest. If it has no arm64 build, or can't load a custom LDIF on first init, use `symas/openldap`. osixia is abandoned and Bitnami's free images moved to `bitnamilegacy` in 2025, so both are out. The LDIF is loaded only when the data volumes are empty, so stop and start keep edits and `down -v` on reset restores the seed. This instantiates the lifecycle decision that governs R4 and R5, with no new lifecycle code. Group membership uses `groupOfNames` with `member`, and no memberOf overlay, because neither Keycloak nor Mattermost needs one.
- KTD2. **Keycloak 26.8.3 runs in `start-dev` with its H2 database on its own volume, and imports the realm on first start.** `start-dev --import-realm` skips a realm that already exists, so the engineer's edits survive restarts (R4) and a new volume gets the realm (R10). A separate volume avoids Postgres's initdb scripts, which run only when Postgres first creates its data and so would never reach an existing lab. Production mode would need HTTPS and a build step and buys nothing here. Keycloak runs natively, not under amd64 emulation.
- KTD3. **Keycloak's public hostname is the host URL `http://localhost:${KEYCLOAK_PORT}`.** The SAML issuer, the login endpoint and the descriptor all name the address the browser uses (R12), which `render_nginx_redirect` solves the same way for nginx. The app nodes and the lab scripts reach Keycloak at `http://keycloak:8080` for server-side calls only. `./lab start` waits for Keycloak's readiness endpoint before seeding SSO, and Keycloak waits for OpenLDAP's healthcheck. This addresses the restart failures CS-Repro reports.
- KTD4. **Mattermost's SSO setup is seeded once per lab, guarded by a marker that `./lab reset` removes.** The step runs after `create_token`. It writes `.lab/sso.done` only after every part has succeeded, and returns at once when the marker exists. A new lab, or an existing lab without SSO, has no marker and gets the full setup once (R10). After that, System Console changes stick, including turning LDAP off or unlinking the group (R11, F2). This is deliberately unlike `set_email_settings`, which rewrites its settings on every start. Each part of the step skips what already exists (team, channel, group link, syncables), so a start after a partial failure finishes the setup instead of failing on a duplicate. The marker follows `create_token`'s token-file pattern.
- KTD5. **The steps `mmctl --local` can't do go through node 1's API with sysadmin's token.** Settings use `mmctl --local config set`, as the email step does. Local mode has no route to link an LDAP group, link a group to a team or channel, or upload the IdP certificate, and `mmctl` has no command for them. So the step calls node 1 over HTTP with the token `create_token` saves in `.lab/sysadmin.token`. The IdP certificate is read from Keycloak's SAML descriptor and uploaded through the API. Signing is verified, and encryption and request signing are off, so Mattermost needs no SP key pair.
- KTD6. **Seed users and groups reuse CS-Repro's cast under a lab domain that collides with nothing.** The users are `professor`, `fry`, `leela`, `bender`, `amy`, `hermes`, `zoidberg`, `scruffy`, `kif` and `nibbler`, with emails `@planetexpress.test`. Their names don't overlap `mmctl sampledata`'s `user-N` accounts or the load's `@sample.mattermost.com` emails, so first logins can't fail on a duplicate. The groups are `crew`, `management` and `staff`, and `crew` is nested in `staff`. `staff` is the linked group, so sync has to resolve nesting. It is linked to a new team `planet-express` and its channel `delivery`, which keeps the sample data's teams unconstrained (R9). Passwords equal usernames, as in CS-Repro.
- KTD7. **The SAML `id` attribute carries the LDAP entryUUID, not Keycloak's user id.** For an LDAP-federated user, Keycloak's own id is `f:<component>:<uuid>`, which never matches the LDAP `IdAttribute`. With SAML-LDAP sync on, that mismatch would deactivate users. A Keycloak mapper sends the user attribute `LDAP_ID` as the SAML `id`, and Mattermost's LDAP `IdAttribute` stays `entryUUID` (R7). One Mattermost account has one auth service, so LDAP and SAML logins land on different users, which is why R6 and AE1 changed.
- KTD9. **The seed logs the `crew` members (`fry`, `leela`, `bender`) in once with LDAP.** Mattermost's LDAP sync skips group members who have no account, so without this the linked team and channel start empty and F1 has nothing to drop. The ready-to-repro decision governs it (R8). The cost is that those three accounts are LDAP-owned (R6). The other seven users keep the choice, and AE3 uses `amy` for SAML.
- KTD8. **The admin password and the port are reset-required settings.** `KEYCLOAK_PORT` joins the other ports in `RESET_REQUIRED_SETTINGS`, and `KEYCLOAK_ADMIN_PASSWORD` joins the lab-local passwords. Both are baked into data at creation, like `GRAFANA_ADMIN_PASSWORD`. `check_state` skips a setting a lab never recorded, so an existing lab starts without a reset (R10).

### High-Level Technical Design

Who talks to whom, and over which address. Browser traffic uses the host ports; everything else stays on the lab network.

```mermaid
flowchart TB
  B[Host browser] -->|https://localhost:MATTERMOST_PORT| N[nginx]
  B -->|http://localhost:KEYCLOAK_PORT: admin console and SAML login| K[Keycloak]
  N --> M[Mattermost nodes]
  M -->|ldap://openldap:389: login and group sync| L[OpenLDAP]
  K -->|ldap://openldap:389: writable federation| L
  S[./lab start seeding on node 1] -->|mmctl --local: settings| M
  S -->|HTTP with sysadmin token: certificate, group links| M
  S -->|http://keycloak:8080: readiness and SAML descriptor| K
```

The SSO seed step on `./lab start`, as directional pseudo-code:

```text
if .lab/sso.done exists: report "SSO already set up" and return
wait until Keycloak is ready (via node 1, deadline like wait_for_nodes)
trigger Keycloak's full LDAP user sync and the group mapper's sync, so the console lists users and groups
set every LdapSettings field, then LdapSettings.Enable and EnableSync (each config set is validated)
set every SamlSettings field except Enable
fetch the realm's SAML descriptor from keycloak:8080, extract the signing certificate as PEM, upload it, then set SamlSettings.Enable
run an LDAP sync and wait for the job
log fry, leela and bender in once with LDAP so they have accounts
create team planet-express and channel delivery unless they exist; link staff, the team and the channel unless linked; make both group-synced
run a second LDAP sync so the crew lands in the team and channel
write .lab/sso.done
```

### Assumptions

- The SSO marker lives under `.lab/`, which `./lab reset` clears along with the data, so the marker and Mattermost's database can't disagree after a reset.
- With SAML synced to LDAP, an LDAP sync between an email change and the next SAML login can update or deactivate the account first. F2's outcome then depends on sync timing, so the README tells the engineer to note when syncs run.
- A Mattermost "Synchronize Now" or `./lab mmctl ldap sync` is how the engineer runs a sync in F1. The default sync interval is left as is.

---

## Implementation Units

### U1. OpenLDAP directory with seed data

- **Goal:** an OpenLDAP container on the lab network holding the seed users and groups, kept across stop and start, and restored by reset.
- **Requirements:** R1, R2, R4, R5. KTD1, KTD6.
- **Dependencies:** none.
- **Files:** `compose.yaml`, `config/openldap/seed.ldif` (new), `lib/lifecycle.sh` (`STOCK_SERVICES`), `tests/lab_test.sh`.
- **Approach:**
  1. Check the candidate image's platforms with `docker buildx imagetools inspect`, then pin tag and index digest (KTD1).
  2. Add the service with a comment saying why it exists, `hostname: openldap`, named volumes for data and config, `networks: [lab]`, `restart: unless-stopped`, no published port, and a healthcheck that runs an `ldapsearch` against the base DN.
  3. Write the LDIF: base DN, `ou=people` with the ten users (`inetOrgPerson`, `uid`, `mail`, `cn`, `sn`, `givenName`, password), and `ou=groups` with `crew`, `management` and `staff` as `groupOfNames`, where `staff` lists `crew`'s DN as a member.
  4. Mount the LDIF where the image loads custom LDIF on first init only.
  5. Add `openldap` to `STOCK_SERVICES`.
- **Patterns to follow:** the Inbucket service and its volume in `compose.yaml`. Postgres's healthcheck and `depends_on` shape.
- **Test scenarios:**
  - lab_test: a first start brings `openldap` up with the other stock services (the fake docker records it in the `compose up` call).
  - e2e, fresh start: `ldapsearch` in the OpenLDAP container finds ten users under `ou=people` and finds `crew` as a member of `staff`.
- **Verification:** a fresh lab's directory holds the seed data, and it still holds an edit after stop and start.

### U2. Keycloak with the lab realm

- **Goal:** Keycloak federates the directory in writable mode and serves the lab realm's SAML client for Mattermost, with its admin console on a localhost port.
- **Requirements:** R1, R3, R4, R5, R12. KTD2, KTD3, KTD7, KTD8.
- **Dependencies:** U1.
- **Files:** `compose.yaml`, `config/keycloak/lab-realm.json` (new, or rendered under `.lab/` if it needs the ports), `lib/render.sh`, `lab.env.example`, `lib/settings.sh`, `lib/preflight.sh`, `lib/lifecycle.sh`, `tests/lab_test.sh`.
- **Approach:**
  1. Pin `quay.io/keycloak/keycloak:26.8.3` by index digest, re-checked at implementation time, after confirming it has an arm64 build.
  2. Run `start-dev --import-realm` with the bootstrap admin from `KEYCLOAK_ADMIN_PASSWORD`, the hostname `http://localhost:${KEYCLOAK_PORT}` (KTD3), health enabled, and the data directory on a named volume. Publish `127.0.0.1:${KEYCLOAK_PORT}:8080`. Use `depends_on` with OpenLDAP healthy, and a healthcheck on the management port's `/health/ready` that needs no curl in the image.
  3. Write the realm `lab`:
     - an LDAP provider with a fixed component id, `editMode` WRITABLE, `syncRegistrations` on, `vendor` other, username and RDN `uid`, UUID `entryUUID`, and bound as the directory admin;
     - user attribute mappers for username, email, first and last name, writable, with `always.read.value.from.ldap` on for email;
     - a group mapper with a fixed component id, in `LDAP_ONLY` mode on `groupOfNames` and `member`, that preserves inheritance;
     - a SAML client `mattermost` with ACS and redirect `https://localhost:${MATTERMOST_PORT}/login/sso/saml`, signed documents and assertions, no encryption, no client signature, and NameID email;
     - SAML attribute mappers `id` from user attribute `LDAP_ID` (KTD7), `email`, `username`, `firstName` and `lastName`.
  4. Fill the two ports into the realm the way `render_files` writes generated files, if Keycloak's own `${VAR}` placeholders aren't enough.
  5. Add the settings:
     - `KEYCLOAK_PORT` (default 18081) in `lab.env.example`, `RESET_REQUIRED_SETTINGS`, the export list and the port validation loop;
     - `KEYCLOAK_ADMIN_PASSWORD` under the lab-local passwords, also reset-required (KTD8);
     - the port in `check_ports` and its case line;
     - `keycloak` in `STOCK_SERVICES`.
- **Execution note:** prove writable federation first in a throwaway container. Edit a user's email and remove a group member in the console, then `ldapsearch` to confirm the change. That's the stop condition, so it comes before the rest of the unit.
- **Patterns to follow:** the Inbucket commit `5a1c734` for port, settings and preflight. `render_nginx_redirect` for host-port URLs. `GRAFANA_ADMIN_PASSWORD` for a password baked in at creation.
- **Test scenarios:**
  - lab_test: a lab from before Keycloak starts without a reset and records `KEYCLOAK_PORT` (template: "lab from before the inbox").
  - lab_test: changing `KEYCLOAK_PORT` on an existing lab asks for a reset.
  - lab_test: a port in use on `KEYCLOAK_PORT` fails preflight and names Keycloak.
  - e2e: the realm's SAML descriptor at `http://keycloak:8080/realms/lab/protocol/saml/descriptor` returns 200, and its SSO location names `http://localhost:<KEYCLOAK_PORT>`.
  - Covers AE2 (directory side). e2e: removing `fry` from `crew` through Keycloak's admin REST removes `fry`'s DN from `crew`'s `member` in LDAP.
- **Verification:** the admin console opens at the printed URL, lists the ten users after a sync, and edits show up in LDAP.

### U3. Mattermost SSO seeding on start

- **Goal:** a fresh or existing lab gets LDAP login, SAML login, SAML-LDAP sync and the `staff` group linked to `planet-express` and `delivery`, with the `crew` members in them. The setup runs to completion once and is not re-applied after that.
- **Requirements:** R6, R7, R8, R9, R10, R11. KTD4, KTD5, KTD6, KTD7, KTD9.
- **Dependencies:** U1, U2.
- **Files:** `lib/seed.sh`, `lib/lifecycle.sh` (`cmd_reset`), `tests/lab_test.sh`.
- **Approach:**
  1. Add a seeding step in `finish_start` after `create_token` and before `check_cluster`, with its own log `.lab/logs/sso.log` and four-space progress lines.
  2. Guard: when `.lab/sso.done` exists, print "SSO already set up" and return (KTD4). Have `cmd_reset` remove the marker with the other `.lab` files.
  3. Wait for Keycloak readiness from node 1, with a deadline and a clear `die` message. Trigger Keycloak's full LDAP user sync and the group mapper's LDAP-to-Keycloak sync through its admin REST API, using the realm's fixed component ids.
  4. Set every `LdapSettings` field with `mmctl --local config set`: server `openldap`, port 389, no connection security, base DN, bind DN and password, user and group filters, `entryUUID` id attributes, `uid` login and username, `mail`, `givenName`, `sn`. Mattermost validates the config on every set, so `LdapSettings.Enable` and `EnableSync` come after the fields they need.
  5. Set every `SamlSettings` field except `Enable`: `EnableSyncWithLdap`, Verify on, Encrypt and SignRequest off, `IdpURL` `http://localhost:${KEYCLOAK_PORT}/realms/lab/protocol/saml`, `IdpDescriptorURL` `http://localhost:${KEYCLOAK_PORT}/realms/lab` (the realm issuer, which Mattermost checks against each assertion), `ServiceProviderIdentifier` `mattermost`, ACS URL, the `id`, `email`, `username`, `firstName` and `lastName` attributes, and a login button text.
  6. Fetch the descriptor from `keycloak:8080`, turn its signing certificate into a PEM, and upload it through the API with the token (KTD5). Only then set `SamlSettings.Enable`, so SAML is never on without a certificate.
  7. Run `ldap sync` and wait for the `ldap_sync` job, as `seed_sample_data` waits for its import job.
  8. Log `fry`, `leela` and `bender` in once through `/api/v4/users/login` with their LDAP passwords, so they have accounts (KTD9).
  9. Create team `planet-express` and channel `delivery` with `mmctl --local` unless they exist. Link `staff` by its remote id, and link it to the team and the channel, unless already linked. Turn on group sync for both, run a second sync, and write `.lab/sso.done`.
- **Patterns to follow:** `seed_sample_data` for the guard and the job wait, `set_email_settings` for the `config set` loop, and `create_token` for using the token.
- **Test scenarios:**
  - lab_test: on a first start, the SSO step runs after `create_token` and before `check_cluster` (the line-order check).
  - lab_test: on a first start, `LdapSettings.Enable` is set after `LdapSettings.LdapServer`, and `SamlSettings.Enable` after the certificate upload.
  - lab_test: when `.lab/sso.done` exists, the second start makes no `config set LdapSettings` or `SamlSettings` calls.
  - lab_test: when the group link fails, no marker is written, and the next start completes the setup without creating the team again.
  - lab_test: `./lab reset` removes `.lab/sso.done`.
  - lab_test: a failing `config set` stops the start and points at `.lab/logs/sso.log` (template: `FAKE_EMAIL_FAIL`).
  - lab_test: the existing count of email `config set` calls on a second start is unchanged.
  - Covers AE1. e2e: `leela` logs in through `/api/v4/users/login` with LDAP credentials, and her account's auth service is `ldap`.
  - Covers AE2. e2e: on a fresh lab, `fry`, `leela` and `bender` are members of `delivery`. After removing `fry` from `crew` in Keycloak and syncing, he isn't.
  - Covers AE6. e2e: node 2 reports `LdapSettings.Enable` true and `SamlSettings.Enable` true.
  - e2e: sysadmin still logs in with email and password (R9).
- **Verification:** a fresh lab shows the SAML button on the login page, LDAP logins work, and `delivery`'s members are the `crew` members.

### U4. Access lines and README

- **Goal:** the engineer can find the Keycloak console, its login, and the seeded users and groups without reading code.
- **Requirements:** R12, R13.
- **Dependencies:** U2, U3.
- **Files:** `lib/lifecycle.sh` (`print_access`), `README.md`, `tests/lab_test.sh`.
- **Approach:**
  1. Add a Keycloak line to `print_access`, which serves both start and status: `http://localhost:${KEYCLOAK_PORT}/admin/master/console/#/lab`, with `admin / <password from lab.env>`.
  2. Update the README:
     - the feature bullet and the Quick start table;
     - the port and password settings rows;
     - step 6 of "How a start works", saying SSO is set up once and the System Console owns it afterwards;
     - a new "SSO" section with the users, groups and passwords, the linked team and channel, how to run a sync, how to switch SAML matching for F2, that the `crew` members are LDAP accounts from the start and every other user's first login method owns their account, that a directory user joins the team and channel only after their first login and the next sync, and that an LDAP sync between an email change and a SAML login can change F2's outcome;
     - the Tests section.
- **Patterns to follow:** commit `605b000`, which changed print_access, the README and lab_test together.
- **Test scenarios:**
  - lab_test: start prints the Keycloak URL with `KEYCLOAK_PORT`.
  - lab_test: status prints the Keycloak URL.
- **Verification:** the start output and the README name the same URL, login and users.

### U5. End-to-end checks across stop, start and reset

- **Goal:** the live checks prove persistence across restarts and the reset, alongside U1 to U3's fresh-start checks.
- **Requirements:** R4, R5, R10. Success Criteria.
- **Dependencies:** U1, U2, U3.
- **Files:** `tests/e2e.sh`, `tests/e2e_checks.py`.
- **Approach:**
  1. Add `KEYCLOAK = "http://keycloak:8080"` to the check constants, and pass `KEYCLOAK_ADMIN_PASSWORD` into `http_check`.
  2. Get an admin token from Keycloak's master realm, and use the admin REST API for edits.
  3. Read LDAP through `ldapsearch` in the OpenLDAP container, using the `psql_lab` pattern.
  4. Put each check in its phase: fresh start, "Stop and start keep data", and "Reset clears everything".
- **Patterns to follow:** the `config-editable` check, which changes state and puts it back. `config_value_on` for node 2. `retry` for anything eventual.
- **Test scenarios:**
  - Covers AE4. e2e: change `professor`'s email through Keycloak before `./lab stop`. After `./lab start`, LDAP still has the new email, the descriptor answers, and the start reports SSO already set up.
  - Covers AE5. e2e: after `./lab reset` and a start, `professor` has his seed email again and `fry` is back in `crew`.
  - e2e: Keycloak's console URL answers on the host port.
- **Verification:** `tests/e2e.sh` passes on a lab the user has freed. AE3 is checked by hand in a browser.

---

## Verification Contract

| Gate | Command | When |
|---|---|---|
| Unit-level lab checks | `tests/lab_test.sh` | Every unit. Needs no running lab. |
| Shell lint | `shellcheck lab lib/*.sh scripts/*.sh tests/*.sh` | Every unit that touches shell. |
| Compose file | `docker compose -f compose.yaml config -q` with a lab.env | U1, U2. |
| Writable federation spike | throwaway OpenLDAP and Keycloak containers, an email edit and a membership edit, then `ldapsearch` | Start of U2, the stop condition. |
| End to end | `tests/e2e.sh` | After U5, and only after the user confirms the lab is free, because it resets the lab. |
| SAML in a browser | log in as a seeded user with SAML, change the email in Keycloak, log in again (AE3) | Hand check by the user after `./lab trust`. |

## Definition of Done

- U1 to U5 are implemented, and `tests/lab_test.sh` and `shellcheck` pass.
- Every pulled image is pinned by tag and index digest, and Keycloak and OpenLDAP run on both supported hosts' architectures.
- An existing lab starts without a reset and gets SSO (AE6). A second start doesn't touch Mattermost's SSO settings (R11).
- The README documents the Keycloak console, the seeded users and groups, the linked team and channel, and the login-method rule.
- `tests/e2e.sh` has been run with the user's go-ahead, or the PR says it hasn't run and why.
- No experimental or abandoned code from the spike is left in the diff.
