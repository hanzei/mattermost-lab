#!/usr/bin/env python3
"""The parts of the lab's SSO setup that mmctl's local mode can't do.

Runs inside the first app node, which reaches Keycloak at keycloak:8080 and
Mattermost on 127.0.0.1:8065. Each step is safe to run again.

    python3 sso_setup.py keycloak         wait for Keycloak, sync the directory into it
    python3 sso_setup.py idp-certificate  upload the realm's signing certificate
    python3 sso_setup.py groups           link staff to planet-express and delivery

Environment: KEYCLOAK_ADMIN_PASSWORD for keycloak, MM_TOKEN for the others.
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

KEYCLOAK = "http://keycloak:8080"
KEYCLOAK_HEALTH = "http://keycloak:9000/health/ready"
MATTERMOST = "http://127.0.0.1:8065"
# The fixed component ids in config/keycloak/lab-realm.json.
LDAP_PROVIDER = "lab-openldap"
GROUP_MAPPER = "lab-openldap-groups"
CREW = ["fry", "leela", "bender"]
GROUP, TEAM, CHANNEL = "staff", "planet-express", "delivery"


def call(method, url, body=None, token=None, content_type="application/json", missing_ok=False):
    """Returns the JSON answer, or None for an empty one or, with missing_ok, a 404."""
    data = None
    if body is not None:
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", content_type)
    if token:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            text = resp.read().decode()
    except urllib.error.HTTPError as e:
        if missing_ok and e.code == 404:
            return None
        sys.exit(f"{method} {url} answered {e.code}: {e.read().decode()[:500]}")
    return json.loads(text) if text.strip() else None


def wait_for(what, check, minutes):
    deadline = time.time() + minutes * 60
    while time.time() < deadline:
        if check():
            return
        time.sleep(5)
    sys.exit(f"{what} within {minutes} minutes")


def keycloak():
    def ready():
        try:
            with urllib.request.urlopen(KEYCLOAK_HEALTH, timeout=5) as resp:
                return resp.status == 200
        except OSError:
            return False

    wait_for("Keycloak wasn't ready", ready, 5)
    form = urllib.parse.urlencode({
        "grant_type": "password", "client_id": "admin-cli",
        "username": "admin", "password": os.environ["KEYCLOAK_ADMIN_PASSWORD"],
    })
    token = call("POST", f"{KEYCLOAK}/realms/master/protocol/openid-connect/token", form,
                 content_type="application/x-www-form-urlencoded")["access_token"]
    base = f"{KEYCLOAK}/admin/realms/lab/user-storage/{LDAP_PROVIDER}"
    user_sync = call("POST", f"{base}/sync?action=triggerFullSync", token=token)
    group_sync = call("POST", f"{base}/mappers/{GROUP_MAPPER}/sync?direction=fedToKeycloak", token=token)
    print(f"Keycloak: {user_sync['status']}; {group_sync['status']}")


def idp_certificate():
    descriptor = urllib.request.urlopen(f"{KEYCLOAK}/realms/lab/protocol/saml/descriptor", timeout=30).read().decode()
    match = re.search(r"<(?:ds:)?X509Certificate>([^<]+)</(?:ds:)?X509Certificate>", descriptor)
    if not match:
        sys.exit("Keycloak's SAML descriptor has no signing certificate")
    # Mattermost wraps the bare base64 in PEM armour itself.
    call("POST", f"{MATTERMOST}/api/v4/saml/certificate/idp", re.sub(r"\s", "", match.group(1)),
         token=os.environ["MM_TOKEN"], content_type="application/x-pem-file")
    print("IdP certificate uploaded")


def latest_ldap_sync(token):
    jobs = call("GET", f"{MATTERMOST}/api/v4/jobs/type/ldap_sync?page=0&per_page=1", token=token)
    return jobs[0] if jobs else None


def ldap_sync(token):
    before = latest_ldap_sync(token)
    call("POST", f"{MATTERMOST}/api/v4/ldap/sync", {}, token=token)

    def done():
        job = latest_ldap_sync(token)
        if not job or (before and job["id"] == before["id"]):
            return False
        if job["status"] in ("error", "canceled"):
            sys.exit(f"The LDAP sync job ended with status {job['status']}: {job.get('data')}")
        return job["status"] == "success"

    wait_for("The LDAP sync didn't finish", done, 5)


def groups():
    token = os.environ["MM_TOKEN"]
    # LDAP sync skips group members without an account, so the crew logs in once.
    for name in CREW:
        call("POST", f"{MATTERMOST}/api/v4/users/login", {"login_id": name, "password": name})

    team = call("GET", f"{MATTERMOST}/api/v4/teams/name/{TEAM}", token=token, missing_ok=True) or call(
        "POST", f"{MATTERMOST}/api/v4/teams",
        {"name": TEAM, "display_name": "Planet Express", "type": "I"}, token=token)
    channel = call("GET", f"{MATTERMOST}/api/v4/teams/{team['id']}/channels/name/{CHANNEL}", token=token, missing_ok=True) or call(
        "POST", f"{MATTERMOST}/api/v4/channels",
        {"team_id": team["id"], "name": CHANNEL, "display_name": "Delivery", "type": "P"}, token=token)

    listed = call("GET", f"{MATTERMOST}/api/v4/ldap/groups?q={GROUP}&page=0&per_page=50", token=token)
    remote = next((g for g in listed.get("groups") or [] if g["name"] == GROUP), None)
    if not remote:
        sys.exit(f"Mattermost doesn't see the LDAP group {GROUP}")
    group = call("POST", f"{MATTERMOST}/api/v4/ldap/groups/{urllib.parse.quote(remote['primary_key'])}/link", {}, token=token)
    for kind, syncable in (("teams", team), ("channels", channel)):
        call("POST", f"{MATTERMOST}/api/v4/groups/{group['id']}/{kind}/{syncable['id']}/link", {"auto_add": True}, token=token)
        call("PUT", f"{MATTERMOST}/api/v4/{kind}/{syncable['id']}/patch", {"group_constrained": True}, token=token)

    ldap_sync(token)
    print(f"{GROUP} linked to team {TEAM} and channel {CHANNEL}")


if __name__ == "__main__":
    {"keycloak": keycloak, "idp-certificate": idp_certificate, "groups": groups}[sys.argv[1]]()
