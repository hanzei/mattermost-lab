#!/usr/bin/env python3
"""HTTP checks for tests/e2e.sh. Runs in a container on the lab network, so it
reaches Prometheus, Loki, Grafana, nginx and every app node by name or address.

    python3 e2e_checks.py <check> [args...]

Each check prints what it saw and exits 0 when it passes. Checks that wait for
data retry for up to two minutes.
"""
import base64
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

PROMETHEUS = "http://prometheus:9090"
LOKI = "http://loki:3100"
GRAFANA = "http://grafana:3000"
GRAFANA_AUTH = "admin:" + os.environ.get("GRAFANA_ADMIN_PASSWORD", "admin")
SYSADMIN = {"login_id": "sysadmin", "password": "Sys@dmin-sample1"}
DASHBOARDS = "/repo/config/grafana/dashboards"


def http(method, url, body=None, headers=None, raw=False):
    data = body
    hdrs = dict(headers or {})
    if isinstance(body, (dict, list)):
        data = json.dumps(body).encode()
        hdrs.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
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


def login(base):
    status, headers, body = http("POST", base + "/api/v4/users/login", SYSADMIN)
    if status != 200:
        raise SystemExit("login through %s failed: HTTP %s %s" % (base, status, body))
    token = headers.get("Token") or headers.get("token")
    return {"Authorization": "Bearer " + token}


def first_channel(base, auth):
    _, _, teams = http("GET", base + "/api/v4/users/me/teams", headers=auth)
    _, _, channels = http("GET", "%s/api/v4/users/me/teams/%s/channels" % (base, teams[0]["id"]), headers=auth)
    return next(c for c in channels if c["type"] == "O")


# --- checks ---------------------------------------------------------------------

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
    auth = {"Authorization": "Basic " + base64.b64encode(GRAFANA_AUTH.encode()).decode()}
    _, _, sources = http("GET", GRAFANA + "/api/datasources", headers=auth)
    uids = sorted(s["uid"] for s in sources)
    health = {u: http("GET", "%s/api/datasources/uid/%s/health" % (GRAFANA, u), headers=auth)[2].get("status")
              for u in ("prometheus", "loki")}
    return uids == ["loki", "prometheus"] and set(health.values()) == {"OK"}, "uids %s, health %s" % (uids, health)


def check_grafana_dashboards():
    """Grafana lists every committed dashboard."""
    auth = {"Authorization": "Basic " + base64.b64encode(GRAFANA_AUTH.encode()).decode()}
    want = set()
    for folder in os.listdir(DASHBOARDS):
        for name in os.listdir(os.path.join(DASHBOARDS, folder)):
            with open(os.path.join(DASHBOARDS, folder, name)) as f:
                want.add(json.load(f)["uid"])

    def attempt():
        _, _, found = http("GET", GRAFANA + "/api/search?type=dash-db&limit=500", headers=auth)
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
    # Other variables match anything.
    if selector:
        selector = re.sub(r'(\w+)\s*=~?\s*"\$\{?\w+\}?"', r'\1=~".+"', selector)

    def attempt():
        if is_loki:
            params = {"start": str(int((time.time() - 3600) * 1e9))}
            if selector:
                params["query"] = selector
            _, _, body = http("GET", "%s/loki/api/v1/label/%s/values?%s" % (LOKI, label, urllib.parse.urlencode(params)))
            values = set(body.get("data") or [])
        else:
            params = {"match[]": selector} if selector else {}
            _, _, body = http("GET", "%s/api/v1/label/%s/values?%s" % (PROMETHEUS, label, urllib.parse.urlencode(params)))
            values = set(body.get("data") or [])
        return all(e in values for e in expected), "%s offers %s" % (variable, sorted(values))
    return retry(attempt)


def check_login_through_nginx():
    """sysadmin logs in through nginx and the sample teams are there."""
    auth = login("http://nginx")
    _, _, teams = http("GET", "http://nginx/api/v4/teams", headers=auth)
    return len(teams) >= 2, "teams: %s" % [t["name"] for t in teams]


def check_file_across_nodes(writer_ip, reader_ip):
    """A file uploaded through one node downloads byte for byte through another."""
    up, down = "http://%s:8065" % writer_ip, "http://%s:8065" % reader_ip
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
    base = "http://%s:8065" % ip
    status, _, body = http("PUT", base + "/api/v4/config/patch",
                           {"ServiceSettings": {"EnableDeveloper": value == "true"}}, login(base))
    return status == 200, "config patch through %s: HTTP %s %s" % (ip, status, "" if status == 200 else body)


def check_create_post(ip):
    base = "http://%s:8065" % ip
    auth = login(base)
    channel = first_channel(base, auth)
    status, _, post = http("POST", base + "/api/v4/posts",
                           {"channel_id": channel["id"], "message": "lab e2e %d" % time.time()}, auth)
    print("POST_ID=%s" % post.get("id", ""))
    return status == 201, "create post: HTTP %s" % status


def check_post(ip, post_id, want):
    """The post exists (want=present) or doesn't (want=absent)."""
    base = "http://%s:8065" % ip
    status, _, _ = http("GET", "%s/api/v4/posts/%s" % (base, post_id), headers=login(base))
    ok = status == 200 if want == "present" else status in (403, 404)
    return ok, "post %s: HTTP %s" % (post_id, status)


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
    "file-across-nodes": check_file_across_nodes,
    "config-editable": check_config_editable,
    "create-post": check_create_post,
    "post": check_post,
}

if __name__ == "__main__":
    ok, detail = CHECKS[sys.argv[1]](*sys.argv[2:])
    print(detail)
    sys.exit(0 if ok else 1)
