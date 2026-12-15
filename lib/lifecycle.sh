# shellcheck shell=bash

COMPOSE_PROJECT_NAME=golden-path
NODE_IMAGE=golden-path-node:local
STOCK_SERVICES="postgres postgres-exporter nginx nginx-exporter log-collector loki prometheus grafana"

compose() {
  local files=(-f "${LAB_DIR}/compose.yaml")
  [[ -f "${LAB_DIR}/.lab/compose.nodes.yml" ]] && files+=(-f "${LAB_DIR}/.lab/compose.nodes.yml")
  # The load generator has its own profile so `up` of the other services leaves
  # it alone; naming the profile here lets stop, down and ps reach it too.
  COMPOSE_PROFILES=load docker compose --project-name "${COMPOSE_PROJECT_NAME}" \
    --project-directory "${LAB_DIR}" "${files[@]}" "$@"
}

node_services() {
  local i out=""
  for (( i = 1; i <= NODE_COUNT; i++ )); do out="${out} $(node_name "${i}")"; done
  echo "${out# }"
}

running_services() { compose ps --status running --services 2>/dev/null; }

in_first() { compose exec -T "$(node_name 1)" "$@"; }

PHASES=""
phase_start() { PHASE_NAME="$1"; PHASE_T0=$(date +%s); say "$1"; }
phase_end() { PHASES="${PHASES}$(printf '  %-34s %4ss' "${PHASE_NAME}" $(( $(date +%s) - PHASE_T0 )))\n"; }

cmd_start() {
  local t0
  t0=$(date +%s)
  phase_start "Preflight"
  preflight
  phase_end

  phase_start "Preparing files and images"
  write_state
  render_files
  mkdir -p "${LAB_DIR}/data" "${LAB_DIR}/.cache/artifacts" "${LAB_DIR}/.lab/logs"
  docker build --quiet --platform linux/amd64 -t "${NODE_IMAGE}" "${LAB_DIR}/images/node" >/dev/null \
    || die "Building the app node image failed."
  phase_end

  phase_start "Starting containers"
  local log="${LAB_DIR}/.lab/logs/compose.log"
  # shellcheck disable=SC2086  # service lists are space-separated on purpose
  compose up -d --remove-orphans ${STOCK_SERVICES} > "${log}" 2>&1 \
    || die_with_log "${log}" "Starting the stock services failed."
  # shellcheck disable=SC2046
  compose up -d --no-recreate $(node_services) >> "${log}" 2>&1 \
    || die_with_log "${log}" "Starting the app nodes failed."
  # nginx reads its upstreams only at start or reload, and the node count may
  # have changed since it started.
  compose exec -T nginx nginx -s reload >> "${log}" 2>&1 || die "Reloading nginx failed."
  phase_end

  start_nodes
  finish_start

  say "Lab is up after $(( $(date +%s) - t0 ))s."
  printf '%b' "${PHASES}"
  print_access
}

cmd_stop() {
  compose stop
}

cmd_reset() {
  compose down -v --remove-orphans
  # The shared files belong to UID 2000, which a host user can't delete on Linux.
  if [[ -d "${LAB_DIR}/data" ]]; then
    docker run --rm --platform linux/amd64 -v "${LAB_DIR}/data:/data" "$(node_base_image)" \
      find /data -mindepth 1 -delete || die "Clearing ${LAB_DIR}/data failed."
  fi
  rm -f "$(state_file)"
  rm -rf "${LAB_DIR}/.lab/logs"
  say "Lab reset. Downloads in .cache/ were kept."
}

cmd_status() {
  compose ps
  echo
  local name running
  running=" $(running_services | tr '\n' ' ') "
  for name in $(node_services); do
    if is_installed "${name}"; then
      echo "${name}: installed"
    elif [[ "${running}" == *" ${name} "* ]]; then
      echo "${name}: running, not installed"
    else
      echo "${name}: not running"
    fi
  done
  echo
  print_access
}

# Runs mmctl in local mode on the first app node, with a terminal when there is one
# so that mmctl can ask for confirmation.
cmd_mmctl() {
  local opts=(-w /tmp -e "MMCTL_LOCAL_SOCKET_PATH=${LOCAL_SOCKET}")
  [[ -t 0 && -t 1 ]] || opts=(-T "${opts[@]}")
  compose exec "${opts[@]}" "$(node_name 1)" "${MMCTL}" --local "$@"
}

print_access() {
  cat <<EOF
Mattermost  http://localhost:${MATTERMOST_PORT}  (sysadmin / Sys@dmin-sample1)
Grafana     http://localhost:${GRAFANA_PORT}  (admin / ${GRAFANA_ADMIN_PASSWORD})
Prometheus  http://localhost:${PROMETHEUS_PORT}
EOF
}
