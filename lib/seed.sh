# shellcheck shell=bash
# After the installs: wait for every node, seed sample data, confirm the
# cluster, then start the steady load.

LOCAL_SOCKET=/var/tmp/mattermost_local.socket
MMCTL=/opt/mattermost/bin/mmctl

finish_start() {
  phase_start "Waiting for every node to answer"
  wait_for_nodes
  phase_end

  phase_start "Seeding sample data"
  seed_sample_data
  phase_end

  phase_start "Checking the cluster"
  check_cluster
  phase_end

  phase_start "Starting the load"
  start_load
  phase_end
}

start_load() {
  local log="${LAB_DIR}/.lab/logs/loadtest.log"
  compose build --quiet loadtest > "${log}" 2>&1 \
    || { tail -n 20 "${log}" >&2; die "Building the load generator failed (log: .lab/logs/loadtest.log)."; }
  # Creates the load's users, teams and channels; it does nothing once they exist.
  # It talks to node 1 alone, not through nginx: a user who joins a team on one
  # node while the other caches their session can stay locked out of that team
  # on the other node, and init then retries forever.
  local node1
  node1="$(node_name 1)"
  compose run --rm --no-deps --entrypoint sh loadtest -c \
    "sed -e 's#http://nginx#http://${node1}:8065#' -e 's#ws://nginx#ws://${node1}:8065#' /etc/loadtest/config.json > /tmp/init.json && exec ltagent init -c /tmp/init.json" \
    >> "${log}" 2>&1 \
    || { tail -n 20 "${log}" >&2; die "Preparing the load failed (log: .lab/logs/loadtest.log)."; }
  compose up -d loadtest >> "${log}" 2>&1 \
    || { tail -n 20 "${log}" >&2; die "Starting the load generator failed (log: .lab/logs/loadtest.log)."; }
}

# Runs a command in node 1.
in_first() { compose exec -T "$(node_name 1)" "$@"; }

# GET on Mattermost's local-mode API in node 1; prints the body.
local_api() { in_first curl -sS --max-time 10 --unix-socket "${LOCAL_SOCKET}" "http://localhost$1"; }

wait_for_nodes() {
  local i ip deadline
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    ip="$(node_ip "${i}")"
    deadline=$(( $(date +%s) + 300 ))
    until in_first curl -fsS --max-time 5 -o /dev/null "http://${ip}:8065/api/v4/system/ping" 2>/dev/null; do
      (( $(date +%s) < deadline )) \
        || die "$(node_name "${i}") didn't answer on ${ip}:8065 within 5 minutes. Look at its install log in .lab/logs/, or run: docker compose exec $(node_name "${i}") journalctl -u mattermost"
      sleep 5
    done
  done
}

# Sample data is seeded once per database: skipped when sysadmin exists.
seed_sample_data() {
  if local_api /api/v4/users/username/sysadmin 2>/dev/null | grep -q '"username":"sysadmin"'; then
    echo "    sample data already there"
    return 0
  fi
  local log="${LAB_DIR}/.lab/logs/sampledata.log"
  in_first bash -c "cd /tmp && MMCTL_LOCAL_SOCKET_PATH=${LOCAL_SOCKET} ${MMCTL} --local sampledata --guests 0" > "${log}" 2>&1 \
    || { tail -n 20 "${log}" >&2; die "Generating sample data failed (log: .lab/logs/sampledata.log)."; }
  # mmctl only queues the import; wait for the job to finish.
  local status="" deadline
  deadline=$(( $(date +%s) + 600 ))
  while (( $(date +%s) < deadline )); do
    status="$(local_api '/api/v4/jobs/type/import_process?page=0&per_page=1' 2>/dev/null \
      | in_first python3 -c 'import json,sys; j=json.load(sys.stdin); print(j[0]["status"] if j else "none")' 2>/dev/null || true)"
    case "${status}" in
      success) echo "    sample data imported"; return 0 ;;
      error|canceled) die "The sample data import job ended with status '${status}'. See the Jobs page in the System Console." ;;
    esac
    sleep 5
  done
  die "The sample data import didn't finish within 10 minutes (last status: ${status:-unknown})."
}

check_cluster() {
  local out="" deadline
  deadline=$(( $(date +%s) + 300 ))
  while :; do
    # shellcheck disable=SC2046  # one argument per node name
    if out="$(in_first python3 - $(node_services) < "${LAB_DIR}/lib/cluster_status.py" 2>&1)"; then
      echo "    ${out}"
      return 0
    fi
    if (( $(date +%s) >= deadline )); then
      if in_first grep -q "test or development license" /var/log/mattermost/mattermost.log 2>/dev/null; then
        out="${out}. Mattermost rejected the license as a test license: set MATTERMOST_SERVICE_ENVIRONMENT=test in lab.env and run ./lab reset"
      fi
      die "The cluster didn't come together within 5 minutes: ${out}"
    fi
    sleep 10
  done
}
