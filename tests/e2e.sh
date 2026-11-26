#!/usr/bin/env bash
# Acceptance run against a real lab. Needs Docker, a license in license/ and
# internet access; takes a long time, since it installs nodes several times.
#
#   tests/e2e.sh
#
# It resets the lab, starts two nodes and checks the install, the cluster, the
# observability stack, shared files, editable config and the load. Then it
# stops and starts (data kept), retries an interrupted install, refuses a
# second installer, reports a failed install, grows to three nodes, and finally
# resets and starts three nodes fresh. It ends with a pass/fail table and the
# lab left running.
#
# Your lab.env is kept: each phase layers its settings on a copy, and the
# original is put back at exit.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHON_IMAGE="docker.io/library/python:3.13-alpine@sha256:9ef1a599f863231c3d91e941389bfdc4a2d6070557243d54df1a4e57015b960e"
PROJECT=golden-path
LOG_DIR="${REPO_DIR}/.lab/e2e"
mkdir -p "${LOG_DIR}"

# --- lab.env handling --------------------------------------------------------------

USER_ENV="${LOG_DIR}/lab.env.user"
if [[ -f "${REPO_DIR}/lab.env" ]]; then cp "${REPO_DIR}/lab.env" "${USER_ENV}"; else : > "${USER_ENV}"; fi
restore_env() { cp "${USER_ENV}" "${REPO_DIR}/lab.env"; [[ -s "${USER_ENV}" ]] || rm -f "${REPO_DIR}/lab.env"; }
trap restore_env EXIT
# The user's settings plus the given overrides.
use_settings() { { cat "${USER_ENV}"; printf '%s\n' "$@"; } > "${REPO_DIR}/lab.env"; }
# shellcheck disable=SC1091  # the lab's own settings files
setting() { (set -a; . "${REPO_DIR}/lab.env.example"; . "${REPO_DIR}/lab.env"; eval "echo \"\${$1}\""); }

# --- results --------------------------------------------------------------------------

RESULTS=()
FAILED=0
TIMINGS=()
check() {
  local name="$1" out
  shift
  if out="$("$@" 2>&1)"; then
    RESULTS+=("PASS  ${name}")
    echo "PASS  ${name}"
  else
    RESULTS+=("FAIL  ${name}")
    FAILED=$((FAILED + 1))
    echo "FAIL  ${name}"
    echo "${out}" | tail -n 15 | sed 's/^/      /'
  fi
}

# Runs ./lab, keeping its output in LAB_OUT and its log under .lab/e2e/.
LAB_RUN=0
run_lab() {
  LAB_RUN=$((LAB_RUN + 1))
  local log="${LOG_DIR}/lab-${LAB_RUN}-$1.log"
  echo "---- ./lab $* (log: ${log#"${REPO_DIR}"/})"
  "${REPO_DIR}/lab" "$@" > "${log}" 2>&1
  LAB_RC=$?
  LAB_OUT="$(cat "${log}")"
  local up
  up="$(sed -n 's/^==> Lab is up after \([0-9]*\)s.*/\1/p' "${log}")"
  [[ -n "${up}" ]] && TIMINGS+=("start #${LAB_RUN} ($(setting NODE_COUNT) nodes, ${2:-}${PHASE_NOTE:-}): ${up}s")
  return 0
}
lab_ok() { [[ "${LAB_RC}" -eq 0 ]] || { echo "${LAB_OUT}" | tail -n 20; return 1; }; }
lab_failed() { [[ "${LAB_RC}" -ne 0 ]]; }
lab_said() { [[ "${LAB_OUT}" == *"$1"* ]] || { echo "output lacks: $1"; return 1; }; }
lab_said_all() { local s; for s in "$@"; do lab_said "${s}" || return 1; done; }
lab_didnt_say() { [[ "${LAB_OUT}" != *"$1"* ]] || { echo "output has: $1"; return 1; }; }

# --- helpers ----------------------------------------------------------------------------

node_ip() { echo "$(setting LAB_SUBNET | sed 's/\.0\/24$//').$((100 + $1))"; }
in_node() { local n="$1"; shift; docker exec -i "${PROJECT}-mm-app-${n}-1" "$@"; }
http_check() {
  docker run --rm -i --network "${PROJECT}_lab" -e "GRAFANA_ADMIN_PASSWORD=$(setting GRAFANA_ADMIN_PASSWORD)" \
    -v "${REPO_DIR}:/repo:ro" "${PYTHON_IMAGE}" python3 /repo/tests/e2e_checks.py "$@"
}
psql_lab() { docker exec -i "${PROJECT}-postgres-1" psql -U mmuser -d mattermost -tAc "$1"; }
nodes_list() { local i out=""; for (( i = 1; i <= $1; i++ )); do out="${out} mm-app-${i}"; done; echo "${out# }"; }

systemd_ok() {
  local state failed
  state="$(in_node "$1" systemctl is-system-running)"
  failed="$(in_node "$1" systemctl --failed --no-legend --plain)"
  echo "state ${state}; failed units: ${failed:-none}"
  [[ "${state}" == running || ( "${state}" == degraded && -z "${failed}" ) ]]
}
units_active() { in_node "$1" systemctl is-active mattermost node_exporter otelcol; }
marker_present() { in_node "$1" test -f /var/lib/golden-path/installed; }
marker_absent() { ! marker_present "$1"; }
one_active_config() { [[ "$(psql_lab 'SELECT count(*) FROM configurations WHERE active')" == 1 ]]; }
one_tarball() {
  local n
  n="$(find "${REPO_DIR}/.cache/artifacts" -name 'mattermost-*-linux-amd64.tar.gz' | wc -l | tr -d ' ')"
  echo "${n} Mattermost tarball(s) in .cache/artifacts"
  [[ "${n}" == 1 ]]
}
config_value_on() { [[ "$(in_node "$1" env MMCTL_LOCAL_SOCKET_PATH=/var/tmp/mattermost_local.socket /opt/mattermost/bin/mmctl --local config get "$2")" == "$3" ]]; }
post_count() { psql_lab 'SELECT count(*) FROM posts'; }
cluster_reports_missing() {
  local out deadline=$(( $(date +%s) + 180 ))
  while (( $(date +%s) < deadline )); do
    if ! out="$(in_node 1 python3 - "$@" < "${REPO_DIR}/lib/cluster_status.py")"; then
      echo "${out}"
      [[ "${out}" == *"not in the cluster: mm-app-2"* ]] && return 0
    fi
    sleep 10
  done
  echo "cluster check never reported mm-app-2 missing: ${out}"
  return 1
}
load_quiet() {
  local errors
  docker ps --filter "name=${PROJECT}-loadtest-1" --filter status=running --format '{{.Names}}' | grep -q loadtest || { echo "load container not running"; return 1; }
  errors="$(docker logs --since 5m "${PROJECT}-loadtest-1" 2>&1 | grep -ciE '401|unauthorized|429|too many requests' || true)"
  echo "${errors} auth or rate-limit errors in the last 5 minutes"
  (( errors < 5 ))
}

stock_services_scraped() {
  local job
  for job in postgres nginx loki grafana prometheus; do http_check prom-up "${job}" "${job}" || return 1; done
}
node1_before_node2() {
  awk '/mm-app-1: installed/ {a = NR} /mm-app-2: installing/ {b = NR} END {exit !(a && b && a < b)}' <<< "${LAB_OUT}"
}
file_was_removed() { [[ -n "$1" ]] || { echo "the uploaded file was never found under data/"; return 1; }; [[ ! -e "$1" ]]; }

observability_checks() {
  local count="$1" nodes
  nodes="$(nodes_list "${count}")"
  # shellcheck disable=SC2086
  {
    check "Prometheus scrapes Mattermost on every node" http_check prom-up mattermost ${nodes}
    check "Prometheus scrapes node_exporter on every node" http_check prom-up node ${nodes}
    check "Prometheus scrapes every node's log shipper" http_check prom-up otelcol ${nodes} log-collector
    check "Prometheus scrapes the stock services" stock_services_scraped
    check "Mattermost serves requests on every node" http_check requests-per-node ${nodes}
    check "Mattermost logs from every node reach Loki" http_check logs-per-node mattermost ${nodes}
    check "Dashboard 15582 offers every node" http_check dashboard-variable mattermost/mattermost-performance-monitoring-v2.json server ${nodes}
    check "Dashboard 1860 offers every node" http_check dashboard-variable node/node-exporter-full.json node ${nodes}
    check "Loki logs dashboard offers every node" http_check dashboard-variable mattermost/mattermost-loki-logs.json service_instance_id ${nodes}
  }
}

# --- the run ------------------------------------------------------------------------------

echo "== Fresh start with two nodes"
use_settings "NODE_COUNT=2"
run_lab reset
PHASE_NOTE="fresh"
run_lab start
check "Two-node start succeeds" lab_ok
check "Node 1 finishes installing before node 2 starts" node1_before_node2
for n in 1 2; do
  check "mm-app-${n}: systemd running" systemd_ok "${n}"
  check "mm-app-${n}: install marker" marker_present "${n}"
  check "mm-app-${n}: mattermost, node_exporter and otelcol active" units_active "${n}"
done
check "Config lives in one active database row" one_active_config
check "The tarball was downloaded once" one_tarball
check "sysadmin logs in through nginx; sample teams exist" http_check login-through-nginx
check "Grafana data sources" http_check grafana-datasources
check "Grafana lists every committed dashboard" http_check grafana-dashboards
psql_lab 'SELECT 1/0' >/dev/null 2>&1
check "Postgres errors appear in Loki" http_check loki '{service_name="postgresql"}' 'division by zero'
check "nginx access lines in Loki name the app node" http_check loki '{service_name="nginx", upstream_node=~"mm-app-.+"}' '"upstream_node":"mm-app-'
observability_checks 2
check "Websocket traffic on at least one node" http_check websocket-traffic
check "The load runs without auth or rate-limit errors" load_quiet

echo "== Shared files and editable config"
FILE_OUT="$(http_check file-across-nodes "$(node_ip 1)" "$(node_ip 2)" 2>&1)"
check "A file uploaded through mm-app-1 downloads through mm-app-2" grep -q "bytes match" <<< "${FILE_OUT}"
FILE_ID="$(sed -n 's/^FILE_ID=//p' <<< "${FILE_OUT}")"
check "Config changed through mm-app-1's API" http_check config-editable "$(node_ip 1)" true
check "mm-app-2 sees the new config value" config_value_on 2 ServiceSettings.EnableDeveloper true
http_check config-editable "$(node_ip 1)" false >/dev/null 2>&1

echo "== Cluster check names a missing node"
in_node 2 systemctl stop mattermost
check "Cluster check reports mm-app-2 missing" cluster_reports_missing mm-app-1 mm-app-2
in_node 2 systemctl start mattermost

echo "== Stop and start keep data"
POST_ID="$(http_check create-post "$(node_ip 1)" 2>/dev/null | sed -n 's/^POST_ID=//p')"
POSTS_BEFORE="$(post_count)"
STOP_T0=$(date +%s)
run_lab stop
check "Stop finishes within a minute" test $(( $(date +%s) - STOP_T0 )) -lt 60
PHASE_NOTE="after stop"
run_lab start
check "Start after stop succeeds" lab_ok
check "Start after stop runs no installer" lab_didnt_say ": installing"
check "Start after stop doesn't seed again" lab_said "sample data already there"
check "The post made before the stop is still there" http_check post "$(node_ip 1)" "${POST_ID}" present
check "Post count unchanged by the restart" test "$(post_count)" == "${POSTS_BEFORE}"

echo "== An interrupted install is retried on the next start"
in_node 2 rm -f /var/lib/golden-path/installed
PHASE_NOTE="node 2 unmarked"
run_lab start
check "Start retries only mm-app-2" lab_said_all "mm-app-1: already installed" "mm-app-2: installing"
check "mm-app-2 marked installed again" marker_present 2

echo "== A second installer isn't started"
in_node 2 rm -f /var/lib/golden-path/installed
# A stand-in installer. Not plain sleep: EL9's sleep re-executes itself through
# coreutils and loses the name.
docker exec -d "${PROJECT}-mm-app-2-1" bash -c 'exec -a install.sh bash -c "sleep 600; true"'
run_lab start
check "Start fails while an installer runs" lab_failed
check "It says an install is already running" lab_said "already running in mm-app-2"
in_node 2 pkill -f 'install.sh -c sleep 600'

echo "== A failed install is reported"
use_settings "NODE_COUNT=2" "DB_PASSWORD=wrong-password"
run_lab start
check "Start with a wrong database password fails" lab_failed
check "It names the failing node" lab_said "mm-app-2: FAILED"
check "It shows the install log's tail" lab_said "Last 40 lines of .lab/logs/mm-app-2-install.log"
check "No marker on the failed node" marker_absent 2
use_settings "NODE_COUNT=2"
PHASE_NOTE="recovering node 2"
run_lab start
check "Start with the right password recovers mm-app-2" lab_ok

echo "== Growing to three nodes"
use_settings "NODE_COUNT=3"
PHASE_NOTE="grow"
run_lab start
check "Start with three nodes succeeds" lab_ok
check "Only mm-app-3 is installed" lab_said_all "mm-app-1: already installed" "mm-app-2: already installed" "mm-app-3: installing"
check "The cluster check passed with three nodes" lab_said "3 nodes in the cluster"
check "nginx sends requests to mm-app-3" http_check loki '{service_name="nginx", upstream_node="mm-app-3"}'

echo "== Reset clears everything"
DATA_FILE="$(find "${REPO_DIR}/data" -path "*${FILE_ID}*" -type f 2>/dev/null | head -1)"
run_lab reset
use_settings "NODE_COUNT=3"
PHASE_NOTE="fresh after reset"
run_lab start
check "Fresh three-node start succeeds" lab_ok
check "All three nodes formed one cluster" lab_said "3 nodes in the cluster"
check "The post from before the reset is gone" http_check post "$(node_ip 1)" "${POST_ID}" absent
check "The uploaded file from before the reset is gone" file_was_removed "${DATA_FILE}"
observability_checks 3

echo
echo "== Results"
printf '%s\n' "${RESULTS[@]}"
echo
echo "== Start times"
printf '  %s\n' "${TIMINGS[@]}"
echo
echo "$(( ${#RESULTS[@]} - FAILED )) passed, ${FAILED} failed. The lab is still running; ./lab stop or ./lab reset when done."
(( FAILED == 0 ))
