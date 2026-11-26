# shellcheck shell=bash
# Installs Mattermost, node_exporter and the log shipper on every app node that
# doesn't have them yet, with Parthenon. Node 1 goes first: it runs the schema
# migrations and seeds the config in the database, and nodes starting together
# against an empty config store race. The rest then install in parallel.

# Written inside a node once install.sh has succeeded there. A recreated
# container doesn't have it, so it gets installed again.
INSTALLED_MARKER=/var/lib/golden-path/installed
SHARED_DIR=/var/opt/mattermost/data

start_nodes() {
  phase_start "Fetching Parthenon"
  fetch_parthenon
  phase_end

  phase_start "Waiting for app nodes"
  wait_for_systemd
  probe_shared_dir
  phase_end

  phase_start "Installing app nodes"
  install_nodes
  phase_end
}

wait_for_systemd() {
  local node state i
  for node in $(node_services); do
    state=""
    for (( i = 0; i < 60; i++ )); do
      state="$(compose exec -T "${node}" systemctl is-system-running 2>/dev/null || true)"
      [[ "${state}" == running || "${state}" == degraded ]] && break
      sleep 2
    done
    [[ "${state}" == running || "${state}" == degraded ]] \
      || die "${node}: systemd didn't finish booting within 2 minutes (state: ${state:-unknown})."
  done
}

as_mattermost() { local node="$1"; shift; compose exec -T -u 2000:2000 "${node}" "$@"; }

# Every node must be able to read, write and delete in the one shared data
# directory as the mattermost user before Mattermost goes in.
probe_shared_dir() {
  local first i j next writer file
  first="$(node_name 1)"
  if ! compose exec -T "${first}" chown 2000:2000 "${SHARED_DIR}" >/dev/null \
     || ! compose exec -T "${first}" chmod 0750 "${SHARED_DIR}" >/dev/null; then
    die "Root on ${first} can't chown the shared data directory (./data)."
  fi
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    writer="$(node_name "${i}")"
    file="${SHARED_DIR}/.lab-probe-${writer}"
    as_mattermost "${writer}" sh -c "echo ${writer} > ${file}" \
      || die "${writer} can't write to the shared data directory (./data) as the mattermost user."
    for (( j = 1; j <= NODE_COUNT; j++ )); do
      [[ "$(as_mattermost "$(node_name "${j}")" cat "${file}" 2>/dev/null)" == "${writer}" ]] \
        || die "$(node_name "${j}") can't read a file ${writer} wrote to the shared data directory (./data)."
    done
    next="$(node_name $(( i % NODE_COUNT + 1 )))"
    as_mattermost "${next}" rm "${file}" \
      || die "${next} can't delete a file ${writer} wrote to the shared data directory (./data)."
  done
}

is_installed() { compose exec -T "$1" test -f "${INSTALLED_MARKER}" >/dev/null 2>&1; }

install_nodes() {
  local i node pending=() pids=() failed=0
  mkdir -p "${LAB_DIR}/.lab/answers" "${LAB_DIR}/.lab/logs"
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    node="$(node_name "${i}")"
    render_answers "${i}" > "${LAB_DIR}/.lab/answers/${node}.yml"
    if is_installed "${node}"; then
      echo "    ${node}: already installed"
    else
      pending+=("${i}")
    fi
  done
  (( ${#pending[@]} > 0 )) || return 0

  # Node 1 alone first, if it needs installing.
  if [[ "${pending[0]}" == 1 ]]; then
    install_node 1 || { report_failure "$(node_name 1)"; die "Installing $(node_name 1) failed; the other nodes need it first."; }
    pending=("${pending[@]:1}")
  fi
  (( ${#pending[@]} > 0 )) || return 0

  for i in "${pending[@]}"; do
    install_node "${i}" &
    pids+=($!)
  done
  for (( i = 0; i < ${#pids[@]}; i++ )); do
    wait "${pids[${i}]}" || { report_failure "$(node_name "${pending[${i}]}")"; failed=$(( failed + 1 )); }
  done
  (( failed == 0 )) || die "${failed} app node(s) failed to install. Fix the cause and run ./lab start again; it retries only those."
}

install_node() {
  local node log t0
  node="$(node_name "$1")"
  log="${LAB_DIR}/.lab/logs/${node}-install.log"
  t0=$(date +%s)
  if compose exec -T "${node}" pgrep -f install.sh >/dev/null 2>&1; then
    echo "An install is already running in ${node}; not starting another. Wait for it to finish, then run ./lab start again." > "${log}"
    return 1
  fi
  echo "    ${node}: installing (log: .lab/logs/${node}-install.log)"
  {
    copy_parthenon_to "${node}" \
      && set_service_environment "${node}" \
      && compose exec -T "${node}" sh -c 'cat > /root/answers.yml' < "${LAB_DIR}/.lab/answers/${node}.yml" \
      && compose exec -T "${node}" bash -c 'cd /opt/parthenon && ./install.sh --answers /root/answers.yml --non-interactive --yes' \
      && compose exec -T "${node}" sh -c "mkdir -p $(dirname "${INSTALLED_MARKER}") && touch ${INSTALLED_MARKER}"
  } > "${log}" 2>&1 < /dev/null || return 1
  echo "    ${node}: installed in $(( $(date +%s) - t0 ))s"
}

# A drop-in for Parthenon's mattermost unit: which license signatures it accepts.
set_service_environment() {
  compose exec -T "$1" sh -c "mkdir -p /etc/systemd/system/mattermost.service.d && printf '[Service]\nEnvironment=MM_SERVICEENVIRONMENT=%s\n' '${MATTERMOST_SERVICE_ENVIRONMENT}' > /etc/systemd/system/mattermost.service.d/golden-path.conf"
}

report_failure() {
  local node="$1"
  echo "    ${node}: FAILED. Last 40 lines of .lab/logs/${node}-install.log:" >&2
  tail -n 40 "${LAB_DIR}/.lab/logs/${node}-install.log" | sed 's/^/      /' >&2
}

# The answer file for node $1: every other node is a cluster peer.
render_answers() {
  local i peers="" sep=""
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    [[ "${i}" == "$1" ]] && continue
    peers="${peers}${sep}\"$(node_ip "${i}")\""
    sep=", "
  done
  sed -e "s|@LAB_SUBNET@|$(sed_escape "${LAB_SUBNET}")|" \
      -e "s|@MATTERMOST_VERSION@|$(sed_escape "${MATTERMOST_VERSION}")|" \
      -e "s|@MATTERMOST_PORT@|$(sed_escape "${MATTERMOST_PORT}")|" \
      -e "s|@LICENSE_FILE@|$(sed_escape "${LICENSE_FILE}")|" \
      -e "s|@DB_PASSWORD@|$(sed_escape "${DB_PASSWORD}")|" \
      -e "s|@PEERS@|${peers}|" \
      "${LAB_DIR}/config/parthenon/answers.yml.tmpl"
}

sed_escape() { printf '%s' "$1" | sed -e 's/[|&\\]/\\&/g'; }
