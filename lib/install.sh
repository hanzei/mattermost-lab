# shellcheck shell=bash
# Installs Mattermost, node_exporter and the log shipper on every app node that
# doesn't have them yet, with Parthenon. Node 1 goes first: it runs the schema
# migrations and seeds the config in the database, and nodes starting together
# against an empty config store race. The rest then install in parallel.

INSTALLED_MARKER=/var/lib/mattermost-lab/installed
SHARED_DIR=/var/opt/mattermost/data
BUILDS_DIR=/var/lib/mattermost-lab/builds

# What each node should run: the SHA-256 of MATTERMOST_TARBALL, or empty for the
# release. The installed marker holds the value a node was installed with, so a
# new build reinstalls every node (Parthenon's upgrade path) and the same build
# twice installs nothing.
BUILD_ID=""

start_nodes() {
  phase_start "Fetching Parthenon"
  fetch_parthenon
  phase_end

  if [[ -n "${MATTERMOST_TARBALL}" ]]; then
    [[ -f "$(parthenon_dir)/roles/artifacts/tasks/tarball.yml" ]] \
      || die "MATTERMOST_TARBALL is set, but this Parthenon can't install a local build. Use one with mattermost_tarball (mm-tomreeve/implement#57)."
    BUILD_ID="$(sha256_of "${MATTERMOST_TARBALL}")"
    say "Installing the local build ${MATTERMOST_TARBALL} (SHA-256 ${BUILD_ID:0:12}...)"
  fi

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

probe_file() { echo "${SHARED_DIR}/.lab-probe-$(node_name "$1")"; }

# Each node writes a file, every node reads them all back, and each file is
# deleted by the next node: about three calls per node.
probe_shared_dir() {
  local i j reader writer files=() got line
  if ! in_first chown 2000:2000 "${SHARED_DIR}" >/dev/null \
     || ! in_first chmod 0750 "${SHARED_DIR}" >/dev/null; then
    die "Root on $(node_name 1) can't chown the shared data directory (./data)."
  fi
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    writer="$(node_name "${i}")"
    files+=("$(probe_file "${i}")")
    as_mattermost "${writer}" sh -c "echo ${writer} > $(probe_file "${i}")" \
      || die "${writer} can't write to the shared data directory (./data) as the mattermost user."
  done
  for (( j = 1; j <= NODE_COUNT; j++ )); do
    reader="$(node_name "${j}")"
    # One line per file, in order; an unreadable file gives an empty line.
    # shellcheck disable=SC2016  # expanded by sh in the node
    got="$(as_mattermost "${reader}" sh -c 'for f; do echo "$(cat "$f" 2>/dev/null)"; done' sh "${files[@]}" || true)"
    i=0
    while IFS= read -r line; do
      i=$(( i + 1 ))
      [[ "${line}" == "$(node_name "${i}")" ]] \
        || die "${reader} can't read a file $(node_name "${i}") wrote to the shared data directory (./data)."
    done <<< "${got}"
    (( i == NODE_COUNT )) \
      || die "${reader} can't read a file $(node_name $(( i + 1 ))) wrote to the shared data directory (./data)."
  done
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    reader="$(node_name $(( i % NODE_COUNT + 1 )))"
    as_mattermost "${reader}" rm "$(probe_file "${i}")" \
      || die "${reader} can't delete a file $(node_name "${i}") wrote to the shared data directory (./data)."
  done
}

is_installed() { compose exec -T "$1" test -f "${INSTALLED_MARKER}" >/dev/null 2>&1; }

# Prints the build a node was installed with; fails when it isn't installed.
installed_build() { compose exec -T "$1" cat "${INSTALLED_MARKER}" 2>/dev/null; }

sha256_of() {
  { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | cut -d' ' -f1
}

node_tarball() { echo "${BUILDS_DIR}/mattermost-${BUILD_ID:0:12}.tar.gz"; }

# Copies the build into a node, once, removing any earlier one.
copy_build_to() {
  [[ -n "${BUILD_ID}" ]] || return 0
  local node="$1" dest
  dest="$(node_tarball)"
  compose exec -T "${node}" test -f "${dest}" && return 0
  echo "Copying ${MATTERMOST_TARBALL} to ${dest}"
  compose exec -T "${node}" sh -c "rm -rf ${BUILDS_DIR} && mkdir -p ${BUILDS_DIR} && cat > ${dest}.tmp && mv ${dest}.tmp ${dest}" \
    < "${MATTERMOST_TARBALL}"
}

install_nodes() {
  local i node build pending=() pids=() failed=0
  mkdir -p "${LAB_DIR}/.lab/answers" "${LAB_DIR}/.lab/logs"
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    node="$(node_name "${i}")"
    render_answers "${i}" > "${LAB_DIR}/.lab/answers/${node}.yml"
    if build="$(installed_build "${node}")"; then
      if [[ "${build}" == "${BUILD_ID}" ]]; then
        echo "    ${node}: already installed"
        continue
      fi
      echo "    ${node}: installed with another build; installing this one"
    fi
    pending+=("${i}")
  done
  (( ${#pending[@]} > 0 )) || return 0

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
      && copy_build_to "${node}" \
      && set_service_environment "${node}" \
      && compose exec -T "${node}" sh -c 'cat > /root/answers.yml' < "${LAB_DIR}/.lab/answers/${node}.yml" \
      && compose exec -T "${node}" bash -c 'cd /opt/parthenon && TMPDIR=/var/tmp ./install.sh --answers /root/answers.yml --non-interactive --yes' \
      && compose exec -T "${node}" sh -c "mkdir -p $(dirname "${INSTALLED_MARKER}") && printf %s '${BUILD_ID}' > ${INSTALLED_MARKER}"
  } > "${log}" 2>&1 < /dev/null || return 1
  echo "    ${node}: installed in $(( $(date +%s) - t0 ))s"
}

# A drop-in for Parthenon's mattermost unit: which license signatures it accepts.
set_service_environment() {
  compose exec -T "$1" sh -c "mkdir -p /etc/systemd/system/mattermost.service.d && printf '[Service]\nEnvironment=MM_SERVICEENVIRONMENT=%s\n' '${MATTERMOST_SERVICE_ENVIRONMENT}' > /etc/systemd/system/mattermost.service.d/mattermost-lab.conf"
}

report_failure() {
  local node="$1"
  echo "    ${node}: FAILED. Last 40 lines of .lab/logs/${node}-install.log:" >&2
  tail -n 40 "${LAB_DIR}/.lab/logs/${node}-install.log" | sed 's/^/      /' >&2
}

render_answers() {
  local i peers="" sep="" channel=pinned version="${MATTERMOST_VERSION}" tarball=""
  # Without a build, the tarball settings are left out: a Parthenon without
  # mattermost_tarball refuses answers that name it, even empty.
  local build_lines=(-e "/@MATTERMOST_TARBALL@/d" -e "/@MATTERMOST_SHA256@/d")
  # Parthenon reads the version from the build itself.
  if [[ -n "${BUILD_ID}" ]]; then
    channel=latest-stable version="" tarball="$(node_tarball)" build_lines=()
  fi
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    [[ "${i}" == "$1" ]] && continue
    peers="${peers}${sep}\"$(node_ip "${i}")\""
    sep=", "
  done
  sed "${build_lines[@]}" \
      -e "s|@LAB_SUBNET@|$(sed_escape "${LAB_SUBNET}")|" \
      -e "s|@MATTERMOST_CHANNEL@|${channel}|" \
      -e "s|@MATTERMOST_VERSION@|$(sed_escape "${version}")|" \
      -e "s|@MATTERMOST_TARBALL@|$(sed_escape "${tarball}")|" \
      -e "s|@MATTERMOST_SHA256@|${BUILD_ID}|" \
      -e "s|@MATTERMOST_PORT@|$(sed_escape "${MATTERMOST_PORT}")|" \
      -e "s|@LICENSE_FILE@|$(sed_escape "$(license_file)")|" \
      -e "s|@DB_PASSWORD@|$(sed_escape "${DB_PASSWORD}")|" \
      -e "s|@PEERS@|${peers}|" \
      "${LAB_DIR}/config/parthenon/answers.yml.tmpl"
}

sed_escape() { printf '%s' "$1" | sed -e 's/[|&\\]/\\&/g'; }
