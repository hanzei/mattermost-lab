#!/usr/bin/env python3
"""Checks that exactly the expected app nodes form one Mattermost cluster.

Runs inside an app node and asks that node's Mattermost, logged in as the
sample data's sysadmin: the cluster status isn't available over the
local-mode socket. Passes when every expected node is in the cluster status,
no other node is, each reports a version, and all share one config hash.

    python3 cluster_status.py mm-app-1 mm-app-2
"""
import json
import sys
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:8065"
SYSADMIN = {"login_id": "sysadmin", "password": "Sys@dmin-sample1"}


def problems_with(nodes, expected):
    by_name = {n.get("hostname", ""): n for n in nodes}
    problems = []
    missing = [name for name in expected if name not in by_name]
    if missing:
        problems.append("not in the cluster: " + ", ".join(missing))
    extra = sorted(set(by_name) - set(expected))
    if extra:
        problems.append("unexpected nodes: " + ", ".join(extra))
    no_version = sorted(name for name, n in by_name.items() if not n.get("version"))
    if no_version:
        problems.append("no version reported by: " + ", ".join(no_version))
    hashes = {n.get("config_hash", "") for n in nodes}
    if len(hashes) > 1:
        problems.append("nodes disagree on the config: " + ", ".join(
            "%s=%s" % (name, n.get("config_hash", "")) for name, n in sorted(by_name.items())))
    return problems


def main(expected):
    try:
        login = urllib.request.Request(BASE + "/api/v4/users/login", data=json.dumps(SYSADMIN).encode(),
                                       headers={"Content-Type": "application/json"}, method="POST")
        with urllib.request.urlopen(login, timeout=10) as resp:
            token = resp.headers["Token"]
        status = urllib.request.Request(BASE + "/api/v4/cluster/status",
                                        headers={"Authorization": "Bearer " + token})
        with urllib.request.urlopen(status, timeout=10) as resp:
            body = resp.read()
    except urllib.error.HTTPError as err:
        print("%s returned HTTP %d: %s" % (err.url, err.code, err.read()[:200].decode(errors="replace")))
        return 1
    except OSError as err:
        print("can't reach Mattermost on this node: %s" % err)
        return 1
    nodes = json.loads(body)
    problems = problems_with(nodes, expected)
    if problems:
        print("; ".join(problems))
        return 1
    print("%d nodes in the cluster, one config (hash %s)" % (len(nodes), nodes[0].get("config_hash", "")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
