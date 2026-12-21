#!/usr/bin/env python3
"""HTTP checks for tests/e2e.sh. Runs in a container on the lab network, so it
reaches Prometheus, Loki, Grafana, nginx, Inbucket, Keycloak, the search engine
and every app node by name or address.

    python3 e2e_checks.py <check> [args...]

Each check prints what it saw and exits 0 when it passes. Checks that wait for
data retry for up to two minutes.
"""
import base64
import json
import os
import re
import socket
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from http.client import HTTPConnection

PROMETHEUS = "http://prometheus:9090"
LOKI = "http://loki:3100"
GRAFANA = "http://grafana:3000"
GRAFANA_AUTH = "admin:" + os.environ.get("GRAFANA_ADMIN_PASSWORD", "admin")
GRAFANA_HEADERS = {"Authorization": "Basic " + base64.b64encode(GRAFANA_AUTH.encode()).decode()}
SYSADMIN = {"login_id": "sysadmin", "password": "Sys@dmin-sample1"}
DASHBOARDS = "/repo/config/grafana/dashboards"
NGINX = "https://nginx"
LAB_CERT = "/repo/.cache/tls/lab.crt"
TOKEN_FILE = "/repo/.lab/sysadmin.token"
INBUCKET = "http://inbucket:9001"
KEYCLOAK = "http://keycloak:8080"


def lab_tls():
    """An SSL context that trusts the lab's certificate and nothing else."""
    return ssl.create_default_context(cafile=LAB_CERT)


def http(method, url, body=None, headers=None, raw=False, context=None):
    data = body
    hdrs = dict(headers or {})
    if isinstance(body, (dict, list)):
        data = json.dumps(body).encode()
        hdrs.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30, context=context) as resp:
            payload = resp.read()
            return resp.status, dict(resp.headers), payload if raw else _json(payload)
    except urllib.error.HTTPError as err:
        payload = err.read()
        return err.code, dict(err.headers), payload if raw else _json(payload)


def _json(payload):
    try:
        return json.loads(payload)
    except ValueError:
        return payload.decode(errors="replace")


def retry(fn, seconds=120, every=5):
    """Calls fn until it returns (True, detail) or time runs out."""
    deadline = time.time() + seconds
    while True:
        ok, detail = fn()
        if ok or time.time() > deadline:
            return ok, detail
        time.sleep(every)


def prom(query):
    _, _, body = http("GET", PROMETHEUS + "/api/v1/query?" + urllib.parse.urlencode({"query": query}))
    return body["data"]["result"]


def loki_lines(query, minutes=15):
    params = {"query": query, "limit": "50", "start": str(int((time.time() - minutes * 60) * 1e9))}
    _, _, body = http("GET", LOKI + "/loki/api/v1/query_range?" + urllib.parse.urlencode(params))
    return [v[1] for s in body["data"]["result"] for v in s["values"]]


def login(base, context=None):
    status, headers, body = http("POST", base + "/api/v4/users/login", SYSADMIN, context=context)
    if status != 200:
        raise SystemExit("login through %s failed: HTTP %s %s" % (base, status, body))
    token = headers.get("Token") or headers.get("token")
    return {"Authorization": "Bearer " + token}


def first_channel(base, auth):
    _, _, teams = http("GET", base + "/api/v4/users/me/teams", headers=auth)
    _, _, channels = http("GET", "%s/api/v4/users/me/teams/%s/channels" % (base, teams[0]["id"]), headers=auth)
    return next(c for c in channels if c["type"] == "O")


def node_url(ip):
    return "http://%s:8065" % ip


def check_prom_up(job, *instances):
    """Every named instance of the job has up == 1."""
    def attempt():
        up = {r["metric"].get("instance"): r["value"][1] for r in prom('up{job="%s"}' % job)}
        missing = [i for i in instances if up.get(i) != "1"]
        return not missing, "up{job=%s}: %s" % (job, up)
    return retry(attempt)


def check_requests_per_node(*nodes):
    """Mattermost is serving requests on every node."""
    def attempt():
        rates = {r["metric"].get("instance"): float(r["value"][1])
                 for r in prom("sum by (instance) (rate(mattermost_http_requests_total[1m]))")}
        return all(rates.get(n, 0) > 0 for n in nodes), "request rate by node: %s" % rates
    return retry(attempt)


def check_websocket_traffic():
    """At least one node is sending websocket events."""
    def attempt():
        result = prom("sum by (instance) (increase(mattermost_websocket_event_total[5m]))")
        values = {r["metric"].get("instance"): float(r["value"][1]) for r in result}
        return any(v > 0 for v in values.values()), "websocket events in 5m by node: %s" % values
    return retry(attempt)


def check_loki(query, *expect):
    """The LogQL query returns lines, containing each expected string somewhere."""
    def attempt():
        lines = loki_lines(query)
        joined = "\n".join(lines)
        return bool(lines) and all(e in joined for e in expect), "%d lines for %s" % (len(lines), query)
    return retry(attempt)


def check_logs_per_node(service, *nodes):
    """Each node has recent log lines from the service in Loki."""
    def attempt():
        counts = {n: len(loki_lines('{service_name="%s", service_instance_id="%s"}' % (service, n))) for n in nodes}
        return all(counts.values()), "%s lines by node: %s" % (service, counts)
    return retry(attempt)


def check_grafana_datasources():
    _, _, sources = http("GET", GRAFANA + "/api/datasources", headers=GRAFANA_HEADERS)
    uids = sorted(s["uid"] for s in sources)
    health = {u: http("GET", "%s/api/datasources/uid/%s/health" % (GRAFANA, u), headers=GRAFANA_HEADERS)[2].get("status")
              for u in ("prometheus", "loki")}
    return uids == ["loki", "prometheus"] and set(health.values()) == {"OK"}, "uids %s, health %s" % (uids, health)


def check_grafana_dashboards():
    """Grafana lists every committed dashboard."""
    want = set()
    for folder in os.listdir(DASHBOARDS):
        for name in os.listdir(os.path.join(DASHBOARDS, folder)):
            with open(os.path.join(DASHBOARDS, folder, name)) as f:
                want.add(json.load(f)["uid"])

    def attempt():
        _, _, found = http("GET", GRAFANA + "/api/search?type=dash-db&limit=500", headers=GRAFANA_HEADERS)
        missing = want - {d["uid"] for d in found}
        return not missing, "missing dashboards: %s" % sorted(missing) if missing else "%d dashboards" % len(want)
    return retry(attempt, seconds=60)


def check_dashboard_variable(path, variable, *expected):
    """The dashboard variable's query offers every expected value."""
    with open(os.path.join(DASHBOARDS, path)) as f:
        dash = json.load(f)
    var = next(v for v in dash["templating"]["list"] if v["name"] == variable)
    query = var["query"]["query"] if isinstance(var["query"], dict) else var["query"]
    is_loki = (var.get("datasource") or {}).get("type") == "loki"
    m = re.fullmatch(r"\s*label_values\((?:(.*),\s*)?(\w+)\)\s*", query)
    if not m:
        return False, "can't evaluate %r" % query
    selector, label = m.group(1), m.group(2)
    if selector:
        selector = re.sub(r'(\w+)\s*=~?\s*"\$\{?\w+\}?"', r'\1=~".+"', selector)

    def attempt():
        if is_loki:
            params = {"start": str(int((time.time() - 3600) * 1e9))}
            if selector:
                params["query"] = selector
            url = "%s/loki/api/v1/label/%s/values?%s" % (LOKI, label, urllib.parse.urlencode(params))
        else:
            params = {"match[]": selector} if selector else {}
            url = "%s/api/v1/label/%s/values?%s" % (PROMETHEUS, label, urllib.parse.urlencode(params))
        _, _, body = http("GET", url)
        values = set(body.get("data") or [])
        return all(e in values for e in expected), "%s offers %s" % (variable, sorted(values))
    return retry(attempt)


def check_login_through_nginx():
    """sysadmin logs in through nginx over HTTPS and the sample teams are there."""
    tls = lab_tls()
    auth = login(NGINX, tls)
    _, _, teams = http("GET", NGINX + "/api/v4/teams", headers=auth, context=tls)
    return len(teams) >= 2, "teams: %s" % [t["name"] for t in teams]


def check_token_through_nginx():
    """The token ./lab start saved authenticates as sysadmin through nginx over HTTPS."""
    with open(TOKEN_FILE) as f:
        token = f.read().strip()
    status, _, me = http("GET", NGINX + "/api/v4/users/me",
                         headers={"Authorization": "Bearer " + token}, context=lab_tls())
    username = me.get("username") if isinstance(me, dict) else None
    return status == 200 and username == "sysadmin", "HTTP %s, user %s" % (status, username)


def check_password_reset_mail(user):
    """A password reset asked for through nginx lands in the user's Inbucket mailbox."""
    mailbox = INBUCKET + "/api/v1/mailbox/" + user

    def messages():
        _, _, body = http("GET", mailbox)
        return body if isinstance(body, list) else []

    before = {m["id"] for m in messages()}
    status, _, body = http("POST", NGINX + "/api/v4/users/password/reset/send",
                           {"email": user + "@sample.mattermost.com"}, context=lab_tls())
    if status != 200:
        return False, "asking for a password reset: HTTP %s %s" % (status, body)

    def attempt():
        new = [m["subject"] for m in messages() if m["id"] not in before]
        return any("password" in s.lower() for s in new), "new mail for %s: %s" % (user, new)
    return retry(attempt)


def check_nginx_untrusted():
    """Without the lab's certificate, the connection fails verification. The
    lab's certificate is taken out of the default trust store first: OrbStack
    copies the host's trusted certificates into containers, so after ./lab trust
    the store has it."""
    lab = "".join(open(LAB_CERT).read().split())
    with open(ssl.get_default_verify_paths().cafile) as bundle:
        pems = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", bundle.read(), re.S)
    others = [pem for pem in pems if "".join(pem.split()) != lab]
    context = ssl.create_default_context(cadata="\n".join(others))
    try:
        http("GET", NGINX + "/api/v4/system/ping", context=context)
    except urllib.error.URLError as err:
        ok = isinstance(err.reason, ssl.SSLCertVerificationError)
        return ok, "default trust store: %s" % err.reason
    return False, "default trust store accepted nginx's certificate"


def check_http_redirect():
    """Plain HTTP on port 80 answers with a permanent redirect to HTTPS."""
    want = "https://localhost:%s/login" % os.environ["MATTERMOST_PORT"]
    conn = HTTPConnection("nginx", 80, timeout=30)
    conn.request("GET", "/login")
    resp = conn.getresponse()
    location = resp.getheader("Location")
    return resp.status == 301 and location == want, "HTTP %s, Location %s, want 301 to %s" % (
        resp.status, location, want)


def check_tls_versions():
    """TLS 1.2 and TLS 1.3 handshakes both succeed against the lab's certificate."""
    seen = {}
    for version in (ssl.TLSVersion.TLSv1_2, ssl.TLSVersion.TLSv1_3):
        ctx = lab_tls()
        ctx.minimum_version = ctx.maximum_version = version
        try:
            with socket.create_connection(("nginx", 443), timeout=10) as sock:
                with ctx.wrap_socket(sock, server_hostname="nginx") as tls:
                    seen[version.name] = tls.version()
        except (OSError, ssl.SSLError) as err:
            seen[version.name] = str(err)
    return all(seen[v] == v.replace("_", ".") for v in seen), "handshakes: %s" % seen


def check_http2():
    """A client offering HTTP/2 gets it."""
    ctx = lab_tls()
    ctx.set_alpn_protocols(["h2", "http/1.1"])
    with socket.create_connection(("nginx", 443), timeout=10) as sock:
        with ctx.wrap_socket(sock, server_hostname="nginx") as tls:
            proto = tls.selected_alpn_protocol()
    return proto == "h2", "ALPN selected %s" % proto


def check_no_hsts():
    """No response through nginx carries a Strict-Transport-Security header."""
    tls = lab_tls()
    found = {}
    for path in ("/", "/login", "/api/v4/system/ping"):
        _, headers, _ = http("GET", NGINX + path, raw=True, context=tls)
        found[path] = {k.lower(): v for k, v in headers.items()}.get("strict-transport-security")
    return not any(found.values()), "Strict-Transport-Security by path: %s" % found


def check_file_across_nodes(writer_ip, reader_ip):
    """A file uploaded through one node downloads byte for byte through another."""
    up, down = node_url(writer_ip), node_url(reader_ip)
    auth = login(up)
    channel = first_channel(up, auth)
    content = os.urandom(64 * 1024)
    boundary = "lab-e2e-boundary"
    body = (("--%s\r\nContent-Disposition: form-data; name=\"channel_id\"\r\n\r\n%s\r\n"
             "--%s\r\nContent-Disposition: form-data; name=\"files\"; filename=\"e2e.bin\"\r\n"
             "Content-Type: application/octet-stream\r\n\r\n") % (boundary, channel["id"], boundary)).encode() \
        + content + ("\r\n--%s--\r\n" % boundary).encode()
    status, _, info = http("POST", up + "/api/v4/files", body,
                           dict(auth, **{"Content-Type": "multipart/form-data; boundary=" + boundary}))
    if status != 201:
        return False, "upload through %s failed: HTTP %s %s" % (writer_ip, status, info)
    file_id = info["file_infos"][0]["id"]
    status, _, got = http("GET", "%s/api/v4/files/%s" % (down, file_id), headers=login(down), raw=True)
    print("FILE_ID=%s" % file_id)
    return status == 200 and got == content, "download through %s: HTTP %s, %d of %d bytes match" % (
        reader_ip, status, len(got) if got == content else 0, len(content))


def check_config_editable(ip, value):
    """The config can be changed through the API, so the System Console isn't read-only."""
    base = node_url(ip)
    status, _, body = http("PUT", base + "/api/v4/config/patch",
                           {"ServiceSettings": {"EnableDeveloper": value == "true"}}, login(base))
    return status == 200, "config patch through %s: HTTP %s %s" % (ip, status, "" if status == 200 else body)


def check_create_post(ip):
    base = node_url(ip)
    auth = login(base)
    channel = first_channel(base, auth)
    status, _, post = http("POST", base + "/api/v4/posts",
                           {"channel_id": channel["id"], "message": "lab e2e %d" % time.time()}, auth)
    print("POST_ID=%s" % post.get("id", ""))
    return status == 201, "create post: HTTP %s" % status


def check_post(ip, post_id, want):
    """The post exists (want=present) or doesn't (want=absent)."""
    base = node_url(ip)
    status, _, _ = http("GET", "%s/api/v4/posts/%s" % (base, post_id), headers=login(base))
    ok = status == 200 if want == "present" else status in (403, 404)
    return ok, "post %s: HTTP %s" % (post_id, status)


def keycloak_admin():
    form = urllib.parse.urlencode({
        "grant_type": "password", "client_id": "admin-cli",
        "username": "admin", "password": os.environ.get("KEYCLOAK_ADMIN_PASSWORD", "admin"),
    }).encode()
    _, _, body = http("POST", KEYCLOAK + "/realms/master/protocol/openid-connect/token", form,
                      {"Content-Type": "application/x-www-form-urlencoded"})
    return {"Authorization": "Bearer " + body["access_token"]}


def keycloak_user(auth, username):
    _, _, users = http("GET", "%s/admin/realms/lab/users?exact=true&username=%s" % (KEYCLOAK, username), headers=auth)
    return users[0]


def check_saml_descriptor():
    """Keycloak's SAML descriptor answers and sends the browser to the host port."""
    status, _, body = http("GET", KEYCLOAK + "/realms/lab/protocol/saml/descriptor", raw=True)
    want = "http://localhost:%s/realms/lab/protocol/saml" % os.environ["KEYCLOAK_PORT"]
    return status == 200 and want.encode() in body, "HTTP %s, names %s: %s" % (status, want, want.encode() in body)


def check_ldap_login(user):
    """A directory user logs in with their LDAP password and gets an LDAP account."""
    status, _, me = http("POST", NGINX + "/api/v4/users/login", {"login_id": user, "password": user}, context=lab_tls())
    service = me.get("auth_service") if isinstance(me, dict) else me
    return status == 200 and service == "ldap", "HTTP %s, auth service %s" % (status, service)


def check_channel_members(team, channel, *users):
    """Each user is in the channel, or, written -user, isn't."""
    tls = lab_tls()
    auth = login(NGINX, tls)
    _, _, ch = http("GET", "%s/api/v4/teams/name/%s/channels/name/%s" % (NGINX, team, channel), headers=auth, context=tls)

    def attempt():
        _, _, members = http("GET", "%s/api/v4/users?in_channel=%s&per_page=200" % (NGINX, ch["id"]), headers=auth, context=tls)
        names = {m["username"] for m in members}
        ok = all((u[1:] not in names) if u.startswith("-") else (u in names) for u in users)
        return ok, "%s has %s" % (channel, sorted(names))
    return retry(attempt)


def check_ldap_sync():
    """Runs an LDAP sync in Mattermost and waits for it to finish."""
    tls = lab_tls()
    auth = login(NGINX, tls)

    def latest():
        _, _, jobs = http("GET", NGINX + "/api/v4/jobs/type/ldap_sync?page=0&per_page=1", headers=auth, context=tls)
        return jobs[0] if jobs else {"id": "", "status": ""}

    before = latest()["id"]
    status, _, body = http("POST", NGINX + "/api/v4/ldap/sync", {}, auth, context=tls)
    if status != 200:
        return False, "starting the sync: HTTP %s %s" % (status, body)

    def attempt():
        job = latest()
        return job["id"] != before and job["status"] == "success", "latest sync job: %s" % job["status"]
    return retry(attempt, seconds=300)


def check_bulk_index(engine):
    """The latest bulk index job succeeded, and the engine holds posts."""
    auth = login(NGINX, lab_tls())

    def attempt():
        _, _, jobs = http("GET", NGINX + "/api/v4/jobs/type/elasticsearch_post_indexing?page=0&per_page=1",
                          headers=auth, context=lab_tls())
        status = jobs[0]["status"] if jobs else "none"
        if status != "success":
            return False, "latest bulk index job: %s" % status
        _, _, count = http("GET", "http://%s:9200/_cat/count/*posts*?format=json" % engine)
        docs = int(count[0]["count"]) if isinstance(count, list) and count else 0
        return docs > 0, "bulk index succeeded; %s holds %d posts" % (engine, docs)
    return retry(attempt, seconds=900, every=15)


def check_search_finds_old_post(engine):
    """Searching for a word from a channel's oldest post finds that post, and the
    engine holds it too: Mattermost falls back to database search, which would
    find the post without the engine."""
    auth = login(NGINX, lab_tls())
    channel = first_channel(NGINX, auth)
    _, _, page = http("GET", "%s/api/v4/channels/%s/posts?per_page=200" % (NGINX, channel["id"]),
                      headers=auth, context=lab_tls())
    posts = sorted(page["posts"].values(), key=lambda p: p["create_at"])
    # Every word must match, so that a few common sample words still single out
    # the post among the first page of hits.
    post, words = next((p, w[:4]) for p in posts for w in [sorted(set(re.findall(r"[a-z]{7,}", p["message"].lower())))] if w)
    word = " ".join(words)

    def attempt():
        _, _, found = http("POST", "%s/api/v4/teams/%s/posts/search" % (NGINX, channel["team_id"]),
                           {"terms": word, "is_or_search": False}, headers=auth, context=lab_tls())
        hits = found.get("order", []) if isinstance(found, dict) else []
        _, _, indexed = http("POST", "http://%s:9200/*posts*/_search" % engine, {"query": {"bool": {"filter": [
            {"ids": {"values": [post["id"]]}}, {"match": {"message": {"query": word, "operator": "and"}}}]}}})
        in_engine = isinstance(indexed, dict) and bool(indexed.get("hits", {}).get("hits"))
        return post["id"] in hits and in_engine, "search for %r: %d hits, post %s %s; %s %s it" % (
            word, len(hits), post["id"], "found" if post["id"] in hits else "missing",
            engine, "matches" if in_engine else "doesn't match")
    return retry(attempt)


def check_keycloak_set_email(user, email):
    """Changes a user's email through Keycloak's admin API, which writes it to LDAP."""
    auth = keycloak_admin()
    user_rep = keycloak_user(auth, user)
    user_rep["email"] = email
    status, _, body = http("PUT", "%s/admin/realms/lab/users/%s" % (KEYCLOAK, user_rep["id"]), user_rep, auth)
    return status == 204, "HTTP %s %s" % (status, body or "")


def check_keycloak_leave_group(user, group):
    """Takes a user out of a group through Keycloak's admin API, which writes it to LDAP."""
    auth = keycloak_admin()
    user_id = keycloak_user(auth, user)["id"]
    _, _, groups = http("GET", "%s/admin/realms/lab/users/%s/groups" % (KEYCLOAK, user_id), headers=auth)
    match = [g for g in groups if g["name"] == group]
    if not match:
        return False, "%s isn't in %s in Keycloak: %s" % (user, group, [g["name"] for g in groups])
    status, _, body = http("DELETE", "%s/admin/realms/lab/users/%s/groups/%s" % (KEYCLOAK, user_id, match[0]["id"]), headers=auth)
    return status == 204, "HTTP %s %s" % (status, body or "")


CHECKS = {
    "prom-up": check_prom_up,
    "requests-per-node": check_requests_per_node,
    "websocket-traffic": check_websocket_traffic,
    "loki": check_loki,
    "logs-per-node": check_logs_per_node,
    "grafana-datasources": check_grafana_datasources,
    "grafana-dashboards": check_grafana_dashboards,
    "dashboard-variable": check_dashboard_variable,
    "login-through-nginx": check_login_through_nginx,
    "token-through-nginx": check_token_through_nginx,
    "password-reset-mail": check_password_reset_mail,
    "nginx-untrusted": check_nginx_untrusted,
    "http-redirect": check_http_redirect,
    "tls-versions": check_tls_versions,
    "http2": check_http2,
    "no-hsts": check_no_hsts,
    "file-across-nodes": check_file_across_nodes,
    "config-editable": check_config_editable,
    "create-post": check_create_post,
    "post": check_post,
    "saml-descriptor": check_saml_descriptor,
    "ldap-login": check_ldap_login,
    "channel-members": check_channel_members,
    "ldap-sync": check_ldap_sync,
    "keycloak-set-email": check_keycloak_set_email,
    "keycloak-leave-group": check_keycloak_leave_group,
    "bulk-index": check_bulk_index,
    "search-finds-old-post": check_search_finds_old_post,
}

if __name__ == "__main__":
    ok, detail = CHECKS[sys.argv[1]](*sys.argv[2:])
    print(detail)
    sys.exit(0 if ok else 1)
