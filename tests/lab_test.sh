#!/usr/bin/env bash
# Fast tests for ./lab's preflight checks and generated files. No Docker needed:
# each test runs a copy of the lab with a fake `docker` on PATH that records
# every call and answers like a healthy Docker would.
#
#   tests/lab_test.sh
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lab-test.XXXXXX")" && pwd)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

# A fresh copy of the lab in its own directory, with a fake docker.
new_lab() {
  LAB="${WORK}/lab-$((PASS + FAIL))"
  mkdir -p "${LAB}/images/node" "${LAB}/license" "${LAB}/bin"
  cp -R "${REPO_DIR}/lab" "${REPO_DIR}/lib" "${REPO_DIR}/lab.env.example" "${REPO_DIR}/compose.yaml" "${LAB}/"
  cp "${REPO_DIR}/images/node/Dockerfile" "${LAB}/images/node/"
  CALLS="${LAB}/docker-calls"
  : > "${CALLS}"
  # FAKE_NETWORKS: "name subnet" lines that `docker network inspect` reports.
  cat > "${LAB}/bin/docker" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "${CALLS}"
case "\$*" in
  "info --format {{.MemTotal}}") echo 17179869184 ;;
  run*"uname -m") echo x86_64 ;;
  "network ls -q") echo net1 ;;
  "network inspect"*) printf '%b' "\${FAKE_NETWORKS:-bridge 172.17.0.0/16\n}" ;;
esac
exit 0
EOF
  chmod +x "${LAB}/bin/docker"
}

add_license() { echo "license" > "${LAB}/license/${1:-mattermost.mattermost-license}"; }

# Runs ./lab in the current test lab; output in OUT, exit status in RC.
run_lab() {
  set +e
  OUT="$(cd "${LAB}" && PATH="${LAB}/bin:${PATH}" ./lab "$@" 2>&1)"
  RC=$?
  set -e
}

check() {
  local name="$1"; shift
  if "$@"; then
    PASS=$((PASS + 1)); echo "ok   ${name}"
  else
    FAIL=$((FAIL + 1)); echo "FAIL ${name}"; echo "     ${OUT//$'\n'/$'\n'     }"
  fi
}

contains() { [[ "$1" == *"$2"* ]]; }
count_lines() { grep -c -- "$2" "$1" || true; }
valid_json() { python3 -m json.tool "$1" >/dev/null; }

# --- license -----------------------------------------------------------------

new_lab
run_lab start
check "no license: start fails" test "${RC}" -ne 0
check "no license: message names the license folder" contains "${OUT}" "${LAB}/license/"
check "no license: no Docker calls" test ! -s "${CALLS}"

new_lab
add_license one.mattermost-license
add_license two.mattermost-license
run_lab start
check "two licenses: start fails" test "${RC}" -ne 0
check "two licenses: lists the first" contains "${OUT}" "one.mattermost-license"
check "two licenses: lists the second" contains "${OUT}" "two.mattermost-license"

# --- rendering -----------------------------------------------------------------

new_lab
add_license
echo "NODE_COUNT=3" > "${LAB}/lab.env"
run_lab start
check "three nodes: start succeeds" test "${RC}" -eq 0
nodes="${LAB}/.lab/compose.nodes.yml"
check "three nodes: three node services" test "$(count_lines "${nodes}" '^  mm-app-[0-9]*:$')" -eq 3
check "three nodes: consecutive static addresses" \
  test "$(grep 'ipv4_address' "${nodes}" | awk '{print $2}' | tr '\n' ' ')" == "172.29.86.101 172.29.86.102 172.29.86.103 "
check "three nodes: hostnames match service names" test "$(count_lines "${nodes}" 'hostname: mm-app-[123]$')" -eq 3
for job in mattermost node otelcol; do
  t="${LAB}/.lab/prometheus/targets/${job}.json"
  check "three nodes: ${job} targets are valid JSON" valid_json "${t}"
  check "three nodes: ${job} targets name mm-app-1..3" \
    test "$(python3 -c 'import json,sys; print(" ".join(t["labels"]["instance"] for t in json.load(open(sys.argv[1]))))' "${t}")" == "mm-app-1 mm-app-2 mm-app-3"
done
check "three nodes: mattermost targets use the metrics port" grep -q '"172.29.86.103:8067"' "${LAB}/.lab/prometheus/targets/mattermost.json"
up="${LAB}/.lab/nginx/upstreams.conf"
check "three nodes: nginx has three upstream servers" test "$(count_lines "${up}" '^    server 172.29.86.10[123]:8065 max_fails=0;$')" -eq 3
check "three nodes: nginx maps each address to its node" \
  test "$(count_lines "${up}" '"172.29.86.10\([123]\):8065" mm-app-\1;')" -eq 3
check "three nodes: app nodes started without recreating" grep -q "up -d --no-recreate mm-app-1 mm-app-2 mm-app-3" "${CALLS}"
check "three nodes: nginx reloaded" grep -q "exec -T nginx nginx -s reload" "${CALLS}"
check "three nodes: state recorded" grep -qx "MATTERMOST_VERSION=12.1.0" "${LAB}/.lab/state.env"

new_lab
add_license
echo "NODE_COUNT=1" > "${LAB}/lab.env"
run_lab start
check "one node: start succeeds" test "${RC}" -eq 0
check "one node: one node service" test "$(count_lines "${LAB}/.lab/compose.nodes.yml" '^  mm-app-[0-9]*:$')" -eq 1
check "one node: one upstream server" test "$(count_lines "${LAB}/.lab/nginx/upstreams.conf" '^    server ')" -eq 1
check "one node: targets are valid JSON" valid_json "${LAB}/.lab/prometheus/targets/node.json"

# --- settings against the recorded state -------------------------------------

new_lab
add_license
mkdir -p "${LAB}/.lab"
printf 'MATTERMOST_VERSION=11.11.4\nLAB_SUBNET=172.29.86.0/24\nMATTERMOST_PORT=18065\nGRAFANA_PORT=13000\nPROMETHEUS_PORT=19090\n' > "${LAB}/.lab/state.env"
echo "MATTERMOST_VERSION=12.1.0" > "${LAB}/lab.env"
run_lab start
check "changed version: start fails" test "${RC}" -ne 0
check "changed version: says to reset" contains "${OUT}" "./lab reset"
check "changed version: names the setting" contains "${OUT}" "MATTERMOST_VERSION"
check "changed version: nothing started" test "$(count_lines "${CALLS}" ' up -d')" -eq 0

new_lab
add_license
mkdir -p "${LAB}/.lab"
printf 'MATTERMOST_VERSION=12.1.0\nLAB_SUBNET=172.29.86.0/24\nMATTERMOST_PORT=18065\nGRAFANA_PORT=13000\nPROMETHEUS_PORT=19090\n' > "${LAB}/.lab/state.env"
echo "NODE_COUNT=4" > "${LAB}/lab.env"
run_lab start
check "changed node count: start succeeds" test "${RC}" -eq 0
check "changed node count: four node services" test "$(count_lines "${LAB}/.lab/compose.nodes.yml" '^  mm-app-[0-9]*:$')" -eq 4

# --- ports and subnet ------------------------------------------------------------

new_lab
add_license
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(); time.sleep(30)' "${port}" &
listener=$!
sleep 1
echo "GRAFANA_PORT=${port}" > "${LAB}/lab.env"
run_lab start
kill "${listener}" 2>/dev/null || true
check "port in use: start fails" test "${RC}" -ne 0
check "port in use: names the port" contains "${OUT}" "${port}"
check "port in use: names the setting" contains "${OUT}" "GRAFANA_PORT"

new_lab
add_license
export FAKE_NETWORKS='bridge 172.17.0.0/16\nother 172.29.0.0/16\n'
run_lab start
unset FAKE_NETWORKS
check "overlapping subnet: start fails" test "${RC}" -ne 0
check "overlapping subnet: names the network" contains "${OUT}" "'other'"

new_lab
add_license
export FAKE_NETWORKS='golden-path_lab 172.29.86.0/24\nother 172.29.87.0/24\n'
run_lab start
unset FAKE_NETWORKS
check "own and neighbouring subnets: start succeeds" test "${RC}" -eq 0

echo
echo "${PASS} passed, ${FAIL} failed"
(( FAIL == 0 ))
