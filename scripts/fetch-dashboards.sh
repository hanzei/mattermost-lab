#!/usr/bin/env bash
# Maintainer script: downloads the published Grafana dashboards the lab ships,
# at pinned revisions, and writes them to config/grafana/dashboards/ ready for
# file provisioning. The committed files are what Grafana loads; the lab never
# runs this at start.
#
#   scripts/fetch-dashboards.sh
#
# File provisioning doesn't resolve a dashboard's import inputs, so each
# ${DS_...} placeholder is rewritten to the lab's fixed data source UIDs
# (prometheus, loki). Panels that need a data source the lab doesn't have are
# dropped. Runs in a throwaway container, so the host needs only Docker.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHON_IMAGE="docker.io/library/python:3.13-alpine@sha256:9ef1a599f863231c3d91e941389bfdc4a2d6070557243d54df1a4e57015b960e"

# mattermost/docs commit for the dashboards in source/samples/grafana-dashboards.
DOCS_COMMIT=4d00011c221e24273d037d2ba761f8aec994deec

# folder  source  id-or-file  revision  output file
DASHBOARDS="
mattermost grafana 15582 8 mattermost-performance-monitoring-v2.json
mattermost grafana 15581 2 collapsed-reply-threads-performance.json
mattermost grafana 2539 2 mattermost-performance-kpi-metrics.json
mattermost grafana 2545 2 mattermost-performance-bonus-metrics.json
mattermost grafana 21305 5 mattermost-notification-health.json
mattermost grafana 21460 2 mattermost-web-app-metrics.json
mattermost grafana 22736 1 mattermost-desktop-app-metrics.json
mattermost grafana 21695 1 mattermost-mobile-performance-metrics.json
mattermost docs server-perf-monitoring-set1.json - mattermost-performance-monitoring.json
mattermost docs mobile-push-notifications-monitoring.json - push-notifications.json
mattermost docs mattermost-loki-logs.json - mattermost-loki-logs.json
node grafana 1860 46 node-exporter-full.json
postgres grafana 9628 8 postgresql-database.json
nginx grafana 12708 1 nginx-exporter.json
nginx grafana 12559 14 nginx-json-logs-loki.json
"

docker run --rm -i \
  -e "DASHBOARDS=${DASHBOARDS}" -e "DOCS_COMMIT=${DOCS_COMMIT}" \
  -v "${REPO_DIR}/config/grafana/dashboards:/out" \
  "${PYTHON_IMAGE}" python3 - <<'PY'
import json
import os
import re
import urllib.request

# The lab's data sources: plugin type -> fixed UID.
UIDS = {"prometheus": "prometheus", "loki": "loki", "__expr__": "__expr__"}
# Legacy dashboards name their data source instead of using an input.
NAMES = {"prometheus": "prometheus", "loki": "loki"}


def fetch(source, ref, rev):
    if source == "grafana":
        url = "https://grafana.com/api/dashboards/%s/revisions/%s/download" % (ref, rev)
    else:
        url = "https://raw.githubusercontent.com/mattermost/docs/%s/source/samples/grafana-dashboards/%s" % (
            os.environ["DOCS_COMMIT"], ref)
    with urllib.request.urlopen(url, timeout=60) as resp:
        return json.load(resp)


def rewrite(dash):
    inputs = {}
    unusable = set()
    for i in dash.get("__inputs", []):
        if i.get("type") != "datasource":
            continue
        plugin = i.get("pluginId")
        if plugin in UIDS:
            inputs[i["name"]] = {"type": plugin, "uid": UIDS[plugin]}
        else:
            unusable.add(i["name"])

    def placeholder(value):
        m = re.fullmatch(r"\$\{(\w+)\}", value or "")
        return m.group(1) if m else None

    def fix_ref(ref):
        if isinstance(ref, str):
            name = placeholder(ref)
            if name in inputs:
                return dict(inputs[name])
            if ref.lower() in NAMES:
                return {"type": ref.lower(), "uid": NAMES[ref.lower()]}
            return ref
        if isinstance(ref, dict):
            uid = ref.get("uid") or ""
            if placeholder(uid) in inputs:
                return dict(ref, uid=inputs[placeholder(uid)]["uid"])
            # A UID left over from the author's own Grafana; template
            # variables ($datasource) stay as they are.
            if ref.get("type") in NAMES and not uid.startswith("$"):
                return dict(ref, uid=NAMES[ref["type"]])
        return ref

    def uses_unusable(node):
        text = json.dumps(node)
        return any("${%s}" % name in text for name in unusable)

    def walk(node):
        if isinstance(node, dict):
            if "panels" in node:
                node["panels"] = [p for p in node["panels"] if not uses_unusable(p)]
            for key, value in list(node.items()):
                if key == "datasource":
                    node[key] = fix_ref(value)
                walk(node[key])
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(dash)
    for key in ("__inputs", "__elements"):
        dash.pop(key, None)
    dash["id"] = None
    leftover = re.findall(r"\$\{DS_\w+\}", json.dumps(dash))
    if leftover:
        raise SystemExit("%s still has unresolved data sources: %s" % (dash.get("title"), sorted(set(leftover))))
    return dash


uids = {}
for line in os.environ["DASHBOARDS"].strip().splitlines():
    folder, source, ref, rev, out = line.split()
    dash = rewrite(fetch(source, ref, rev))
    if dash.get("uid") in uids:
        raise SystemExit("%s and %s share the UID %s" % (uids[dash["uid"]], out, dash["uid"]))
    uids[dash.get("uid")] = out
    os.makedirs("/out/" + folder, exist_ok=True)
    with open("/out/%s/%s" % (folder, out), "w") as f:
        json.dump(dash, f, indent=2, sort_keys=True)
        f.write("\n")
    print("%-10s %-48s %s" % (folder, out, dash.get("title")))
PY
