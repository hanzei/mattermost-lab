#!/usr/bin/env bash
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_DIR="${REPO_DIR}"
die() { printf 'Error: %b\n' "$*" >&2; exit 1; }
# shellcheck source=lib/settings.sh
. "${LAB_DIR}/lib/settings.sh"
# shellcheck source=lib/render.sh
. "${LAB_DIR}/lib/render.sh"
# shellcheck source=lib/lifecycle.sh
. "${LAB_DIR}/lib/lifecycle.sh"
# shellcheck source=lib/install.sh
. "${LAB_DIR}/lib/install.sh"
# shellcheck source=lib/seed.sh
. "${LAB_DIR}/lib/seed.sh"
# shellcheck source=lib/search.sh
. "${LAB_DIR}/lib/search.sh"
# shellcheck source=lib/python_image.sh
. "${LAB_DIR}/lib/python_image.sh"
LOG_DIR="${REPO_DIR}/.lab/e2e"
mkdir -p "${LOG_DIR}"

USER_ENV="${LOG_DIR}/lab.env.user"
if [[ -f "${REPO_DIR}/lab.env" ]]; then cp "${REPO_DIR}/lab.env" "${USER_ENV}"; else : > "${USER_ENV}"; fi
restore_env() { cp "${USER_ENV}" "${REPO_DIR}/lab.env"; [[ -s "${USER_ENV}" ]] || rm -f "${REPO_DIR}/lab.env"; }
trap restore_env EXIT
use_settings() { { cat "${USER_ENV}"; printf '%s\n' "$@"; } > "${REPO_DIR}/lab.env"; load_settings; }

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
  [[ -n "${up}" ]] && TIMINGS+=("start #${LAB_RUN} (${NODE_COUNT} nodes, ${2:-}${PHASE_NOTE:-}): ${up}s")
  return 0
}
lab_ok() { [[ "${LAB_RC}" -eq 0 ]] || { echo "${LAB_OUT}" | tail -n 20; return 1; }; }
lab_failed() { [[ "${LAB_RC}" -ne 0 ]]; }
lab_said() { [[ "${LAB_OUT}" == *"$1"* ]] || { echo "output lacks: $1"; return 1; }; }
lab_said_all() { local s; for s in "$@"; do lab_said "${s}" || return 1; done; }
lab_didnt_say() { [[ "${LAB_OUT}" != *"$1"* ]] || { echo "output has: $1"; return 1; }; }

in_node() { local n="$1"; shift; docker exec -i "${COMPOSE_PROJECT_NAME}-$(node_name "${n}")-1" "$@"; }
http_check() {
  docker run --rm -i --network "${COMPOSE_PROJECT_NAME}_lab" -e "GRAFANA_ADMIN_PASSWORD=${GRAFANA_ADMIN_PASSWORD}" \
    -e "MATTERMOST_PORT=${MATTERMOST_PORT}" -e "KEYCLOAK_PORT=${KEYCLOAK_PORT}" -e "KEYCLOAK_ADMIN_PASSWORD=${KEYCLOAK_ADMIN_PASSWORD}" \
    -v "${REPO_DIR}:/repo:ro" "${PYTHON_IMAGE}" python3 /repo/tests/e2e_checks.py "$@"
}
cert_sum() { cksum < "${REPO_DIR}/.cache/tls/lab.crt"; }
token_sum() { cksum < "${REPO_DIR}/.lab/sysadmin.token"; }
# Trusting it in a browser must vouch for nothing but the lab.
cert_not_ca() { docker exec "${COMPOSE_PROJECT_NAME}-nginx-1" openssl x509 -in /etc/nginx/tls/lab.crt -noout -text | grep -q 'CA:FALSE'; }
# Prints one LDAP attribute of the entries the filter matches, one value a line.
ldap_values() {
  docker exec "${COMPOSE_PROJECT_NAME}-openldap-1" ldapsearch -x -LLL -o ldif-wrap=no -H ldap://localhost \
    -D "uid=admin,${LDAP_BASE_DN}" -w "${LDAP_ADMIN_PASSWORD}" -b "${LDAP_BASE_DN}" "$1" "$2" | sed -n "s/^$2: //p"
}
ldap_has() { ldap_values "$1" "$2" | grep -qxF -- "$3" || { echo "$2 of $1: $(ldap_values "$1" "$2" | tr '\n' ' ')"; return 1; }; }
# The entry must be readable, so a failed search can't pass as "lacks".
ldap_lacks() {
  local values
  [[ -n "$(ldap_values "$1" dn)" ]] || { echo "no entry for $1"; return 1; }
  values="$(ldap_values "$1" "$2")" || { echo "searching $2 of $1 failed"; return 1; }
  ! grep -qxF -- "$3" <<<"${values}" || { echo "$2 of $1 still has $3"; return 1; }
}
ten_ldap_users() { [[ "$(ldap_values '(objectClass=inetOrgPerson)' uid | wc -l | tr -d ' ')" == 10 ]]; }
keycloak_console() { curl -fsS -o /dev/null "http://localhost:${KEYCLOAK_PORT}/admin/master/console/"; }
psql_lab() { docker exec -i "${COMPOSE_PROJECT_NAME}-postgres-1" psql -U mmuser -d mattermost -tAc "$1"; }

systemd_ok() {
  local state failed
  state="$(in_node "$1" systemctl is-system-running)"
  failed="$(in_node "$1" systemctl --failed --no-legend --plain)"
  echo "state ${state}; failed units: ${failed:-none}"
  [[ "${state}" == running || ( "${state}" == degraded && -z "${failed}" ) ]]
}
units_active() { in_node "$1" systemctl is-active mattermost node_exporter otelcol; }
marker_present() { in_node "$1" test -f "${INSTALLED_MARKER}"; }
marker_absent() { ! marker_present "$1"; }
one_active_config() { [[ "$(psql_lab 'SELECT count(*) FROM configurations WHERE active')" == 1 ]]; }
# Counts only this version's tarballs: the cache keeps earlier versions too.
one_tarball() {
  local n
  [[ -z "${MATTERMOST_TARBALL}" ]] || { echo "a local build, so nothing was downloaded"; return 0; }
  n="$(find "${REPO_DIR}/.cache/artifacts" -name "mattermost-*${MATTERMOST_VERSION}-linux-amd64.tar.gz" | wc -l | tr -d ' ')"
  echo "${n} Mattermost ${MATTERMOST_VERSION} tarball(s) in .cache/artifacts"
  [[ "${n}" == 1 ]]
}
# mmctl prints the value as JSON, so a string comes with its quotes.
config_value_on() { [[ "$(in_node "$1" env "MMCTL_LOCAL_SOCKET_PATH=${LOCAL_SOCKET}" "${MMCTL}" --local config get "$2")" == "$3" ]]; }
# Posts created up to the cutoff (ms), so the running load doesn't change the count.
post_count() { psql_lab "SELECT count(*) FROM posts WHERE createat <= $1"; }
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
# No container or index volume of the engine is left.
engine_gone() {
  local left
  left="$(docker ps -a --format '{{.Names}}' --filter "name=${COMPOSE_PROJECT_NAME}-$1-1"; docker volume ls -q --filter "name=${COMPOSE_PROJECT_NAME}_$1-data")"
  [[ -z "${left}" ]] || { echo "left over: ${left}"; return 1; }
}
load_quiet() {
  local errors
  docker ps --filter "name=${COMPOSE_PROJECT_NAME}-loadtest-1" --filter status=running --format '{{.Names}}' | grep -q loadtest || { echo "load container not running"; return 1; }
  errors="$(docker logs --since 5m "${COMPOSE_PROJECT_NAME}-loadtest-1" 2>&1 | grep -ciE '401|unauthorized|429|too many requests' || true)"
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
file_was_removed() {
  [[ -n "$1" ]] || { echo "the upload check gave no file id"; return 1; }
  [[ -n "$2" ]] || { echo "the uploaded file was never found under data/"; return 1; }
  [[ ! -e "$2" ]]
}

observability_checks() {
  local nodes
  nodes="$(node_services)"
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
check "sysadmin logs in through nginx over HTTPS; sample teams exist" http_check login-through-nginx
check "sysadmin's saved token works through nginx over HTTPS" http_check token-through-nginx
check "Start prints the token" lab_said "sysadmin token: $(cat "${REPO_DIR}/.lab/sysadmin.token" 2>/dev/null)"
check "A password reset email reaches Inbucket" http_check password-reset-mail user-1
check "mm-app-2 sends its mail to Inbucket too" config_value_on 2 EmailSettings.SMTPServer '"inbucket"'
check "Without the lab's certificate, nginx fails verification" http_check nginx-untrusted
check "Plain HTTP redirects permanently to HTTPS" http_check http-redirect
check "nginx accepts TLS 1.2 and TLS 1.3" http_check tls-versions
check "nginx speaks HTTP/2" http_check http2
check "nginx sends no HSTS header" http_check no-hsts
check "The certificate is not a CA" cert_not_ca
check "The load reaches nginx over HTTPS" http_check loki '{service_name="nginx"} != "Python-urllib"' '"scheme":"https"'
check "Grafana data sources" http_check grafana-datasources
check "Grafana lists every committed dashboard" http_check grafana-dashboards
psql_lab 'SELECT 1/0' >/dev/null 2>&1
check "Postgres errors appear in Loki" http_check loki '{service_name="postgresql"}' 'division by zero'
check "nginx access lines in Loki name the app node" http_check loki '{service_name="nginx", upstream_node=~"mm-app-.+"}' '"upstream_node":"mm-app-'
observability_checks
check "Websocket traffic on at least one node" http_check websocket-traffic

echo "== SSO"
check "The directory holds the ten seed users" ten_ldap_users
check "crew is nested in staff" ldap_has '(cn=staff)' member "cn=crew,ou=Groups,${LDAP_BASE_DN}"
check "Keycloak's console answers on the host port" keycloak_console
check "Keycloak's SAML descriptor names the host port" http_check saml-descriptor
check "mm-app-2 has LDAP on" config_value_on 2 LdapSettings.Enable true
check "mm-app-2 has SAML on" config_value_on 2 SamlSettings.Enable true
check "leela logs in with LDAP" http_check ldap-login leela
check "The crew is in the linked channel" http_check channel-members planet-express delivery fry leela bender
check "Keycloak takes fry out of crew" http_check keycloak-leave-group fry crew
check "LDAP no longer lists fry in crew" ldap_lacks '(cn=crew)' member "uid=fry,ou=Users,${LDAP_BASE_DN}"
check "Mattermost's LDAP sync finishes" http_check ldap-sync
check "fry left the linked channel; leela and bender stayed" http_check channel-members planet-express delivery -fry leela bender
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

echo "== Search"
SEARCH_POST_ID="$(http_check create-post "$(node_ip 1)" 2>/dev/null | sed -n 's/^POST_ID=//p')"
use_settings "NODE_COUNT=2" "SEARCH_ENGINE=opensearch"
PHASE_NOTE="OpenSearch on"
run_lab start
check "Start with OpenSearch succeeds" lab_ok
check "It restarts Mattermost for the new backend" lab_said "restarted Mattermost for the new engine"
check "mm-app-2 searches with OpenSearch" config_value_on 2 ElasticsearchSettings.Backend '"opensearch"'
check "The bulk index fills OpenSearch" http_check bulk-index opensearch
check "Search finds a post from before search was on" http_check search-finds-old-post
check "Prometheus scrapes the search exporter" http_check prom-up search opensearch
check "OpenSearch's log reaches Loki" http_check loki '{service_name="search"}' 'opensearch'
run_lab start
check "A second start leaves search alone" lab_said "opensearch 2.19.9 already set up"
use_settings "NODE_COUNT=2" "SEARCH_ENGINE=elasticsearch"
PHASE_NOTE="switch to Elasticsearch"
run_lab start
check "Switching to Elasticsearch succeeds" lab_ok
check "No OpenSearch container or index is left" engine_gone opensearch
check "mm-app-2 searches with Elasticsearch" config_value_on 2 ElasticsearchSettings.Backend '"elasticsearch"'
check "The bulk index fills Elasticsearch" http_check bulk-index elasticsearch
check "Search finds the old post through Elasticsearch" http_check search-finds-old-post
use_settings "NODE_COUNT=2"
PHASE_NOTE="search off"
run_lab start
check "Turning search off succeeds" lab_ok
check "mm-app-2 has indexing off" config_value_on 2 ElasticsearchSettings.EnableIndexing false
check "No Elasticsearch container or index is left" engine_gone elasticsearch
check "Posts survive the switches" http_check post "$(node_ip 1)" "${SEARCH_POST_ID}" present

echo "== Stop and start keep data"
POST_ID="$(http_check create-post "$(node_ip 1)" 2>/dev/null | sed -n 's/^POST_ID=//p')"
# Five seconds back, so every post up to the cutoff has committed.
CUTOFF_MS="$(psql_lab 'SELECT ((extract(epoch FROM now()) - 5) * 1000)::bigint')"
CERT_BEFORE_STOP="$(cert_sum)"
TOKEN_BEFORE_STOP="$(token_sum)"
check "Keycloak changes professor's email" http_check keycloak-set-email professor farnsworth@planetexpress.test
POSTS_BEFORE="$(post_count "${CUTOFF_MS}")"
STOP_T0=$(date +%s)
run_lab stop
check "Stop finishes within a minute" test $(( $(date +%s) - STOP_T0 )) -lt 60
PHASE_NOTE="after stop"
run_lab start
check "Start after stop succeeds" lab_ok
check "Start after stop runs no installer" lab_didnt_say ": installing"
check "Start after stop doesn't seed again" lab_said "sample data already there"
check "The post made before the stop is still there" http_check post "$(node_ip 1)" "${POST_ID}" present
check "Post count unchanged by the restart" test "$(post_count "${CUTOFF_MS}")" == "${POSTS_BEFORE}"
check "The certificate survives stop and start" test "$(cert_sum)" == "${CERT_BEFORE_STOP}"
check "The token survives stop and start" test "$(token_sum)" == "${TOKEN_BEFORE_STOP}"
check "The email change survives stop and start" ldap_has '(uid=professor)' mail farnsworth@planetexpress.test
check "Keycloak's SAML descriptor answers after the restart" http_check saml-descriptor
check "Start after stop leaves SSO alone" lab_said "SSO already set up"

echo "== An interrupted install is retried on the next start"
in_node 2 rm -f "${INSTALLED_MARKER}"
PHASE_NOTE="node 2 unmarked"
run_lab start
check "Start retries only mm-app-2" lab_said_all "mm-app-1: already installed" "mm-app-2: installing"
check "mm-app-2 marked installed again" marker_present 2

echo "== A second installer isn't started"
in_node 2 rm -f "${INSTALLED_MARKER}"
# A stand-in installer. Not plain sleep: EL9's sleep re-executes itself through
# coreutils and loses the name.
docker exec -d "${COMPOSE_PROJECT_NAME}-mm-app-2-1" bash -c 'exec -a install.sh bash -c "sleep 600; true"'
run_lab start
check "Start fails while an installer runs" lab_failed
check "It says an install is already running" lab_said "already running in mm-app-2"
in_node 2 pkill -f 'install.sh -c sleep 600'

echo "== A failed install is reported"
# A Parthenon whose installer always fails.
BROKEN_PARTHENON="${LOG_DIR}/broken-parthenon"
mkdir -p "${BROKEN_PARTHENON}"
printf '#!/bin/sh\necho "install.sh: failing on purpose for tests/e2e.sh" >&2\nexit 1\n' > "${BROKEN_PARTHENON}/install.sh"
chmod +x "${BROKEN_PARTHENON}/install.sh"
# Looks like a Parthenon that installs local builds, so a lab.env with
# MATTERMOST_TARBALL gets as far as the installer.
mkdir -p "${BROKEN_PARTHENON}/roles/artifacts/tasks"
touch "${BROKEN_PARTHENON}/roles/artifacts/tasks/tarball.yml"
use_settings "NODE_COUNT=2" "PARTHENON_DIR=${BROKEN_PARTHENON}"
run_lab start
check "Start with a failing installer fails" lab_failed
check "It names the failing node" lab_said "mm-app-2: FAILED"
check "It shows the install log's tail" lab_said "Last 40 lines of .lab/logs/mm-app-2-install.log"
check "No marker on the failed node" marker_absent 2
use_settings "NODE_COUNT=2"
PHASE_NOTE="recovering node 2"
run_lab start
check "Start with the real installer recovers mm-app-2" lab_ok

echo "== Growing to three nodes"
use_settings "NODE_COUNT=3"
PHASE_NOTE="grow"
run_lab start
check "Start with three nodes succeeds" lab_ok
check "Only mm-app-3 is installed" lab_said_all "mm-app-1: already installed" "mm-app-2: already installed" "mm-app-3: installing"
check "The cluster check passed with three nodes" lab_said "3 nodes in the cluster"
check "nginx sends requests to mm-app-3" http_check loki '{service_name="nginx", upstream_node="mm-app-3"}'

echo "== Reset clears everything"
DATA_FILE=""
[[ -n "${FILE_ID}" ]] && DATA_FILE="$(find "${REPO_DIR}/data" -path "*${FILE_ID}*" -type f 2>/dev/null | head -1)"
CERT_BEFORE_RESET="$(cert_sum)"
TOKEN_BEFORE_RESET="$(token_sum)"
run_lab reset
use_settings "NODE_COUNT=3"
PHASE_NOTE="fresh after reset"
run_lab start
check "Fresh three-node start succeeds" lab_ok
check "All three nodes formed one cluster" lab_said "3 nodes in the cluster"
check "The certificate survives a reset" test "$(cert_sum)" == "${CERT_BEFORE_RESET}"
check "nginx serves it after the reset" http_check login-through-nginx
check "Reset gives sysadmin a new token" test "$(token_sum)" != "${TOKEN_BEFORE_RESET}"
check "The new token works through nginx" http_check token-through-nginx
check "The post from before the reset is gone" http_check post "$(node_ip 1)" "${POST_ID}" absent
check "The uploaded file from before the reset is gone" file_was_removed "${FILE_ID}" "${DATA_FILE}"
check "Reset restores professor's email" ldap_has '(uid=professor)' mail professor@planetexpress.test
check "Reset puts fry back in crew" ldap_has '(cn=crew)' member "uid=fry,ou=Users,${LDAP_BASE_DN}"
check "Reset sets up SSO again" lab_said "staff linked to team planet-express"
observability_checks

echo
echo "== Results"
printf '%s\n' "${RESULTS[@]}"
echo
echo "== Start times"
printf '  %s\n' "${TIMINGS[@]}"
echo
echo "$(( ${#RESULTS[@]} - FAILED )) passed, ${FAILED} failed. The lab is still running; ./lab stop or ./lab reset when done."
(( FAILED == 0 ))
