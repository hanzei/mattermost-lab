# shellcheck shell=bash

COMPOSE_PROJECT_NAME=mattermost-lab
NODE_IMAGE=mattermost-lab-node:local
STOCK_SERVICES="postgres postgres-exporter nginx nginx-exporter log-collector loki prometheus grafana inbucket openldap keycloak"

compose() {
  local files=(-f "${LAB_DIR}/compose.yaml")
  [[ -f "${LAB_DIR}/.lab/compose.nodes.yml" ]] && files+=(-f "${LAB_DIR}/.lab/compose.nodes.yml")
  # The load generator and the search engines have profiles of their own, so
  # that `up` of the other services leaves them alone. Naming the profiles here
  # lets stop, down and ps reach them too; `up` always names its services.
  # shellcheck disable=SC2153  # SEARCH_ENGINES comes from lib/search.sh
  COMPOSE_PROFILES="load,${SEARCH_ENGINES// /,}" docker compose --project-name "${COMPOSE_PROJECT_NAME}" \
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
  make_certificate
  mkdir -p "${LAB_DIR}/data" "${LAB_DIR}/.cache/artifacts" "${LAB_DIR}/.lab/logs"
  docker build --quiet --platform linux/amd64 -t "${NODE_IMAGE}" "${LAB_DIR}/images/node" >/dev/null \
    || die "Building the app node image failed."
  phase_end

  phase_start "Starting containers"
  local log="${LAB_DIR}/.lab/logs/compose.log"
  # shellcheck disable=SC2086  # service lists are space-separated on purpose
  compose up -d --remove-orphans ${STOCK_SERVICES} > "${log}" 2>&1 \
    || die_with_log "${log}" "Starting the stock services failed."
  start_search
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

# Kept by ./lab reset, like the downloads, so a browser that trusts it once keeps
# trusting it. Delete the folder to get a new one.
tls_dir() { echo "${LAB_DIR}/.cache/tls"; }

# nginx's self-signed certificate. It is made with nginx's own image, as the host
# user, so nothing but Docker is needed. It is not a CA (CA:FALSE), so trusting
# it vouches for localhost and nginx and nothing else.
make_certificate() {
  local dir
  dir="$(tls_dir)"
  [[ -f "${dir}/lab.crt" && -f "${dir}/lab.key" ]] && return 0
  mkdir -p "${dir}"
  local log="${LAB_DIR}/.lab/logs/certificate.log"
  mkdir -p "$(dirname "${log}")"
  compose run --rm --no-deps --user "$(id -u):$(id -g)" -v "${dir}:/tls" --entrypoint openssl nginx \
    req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 825 \
    -subj /CN=localhost -addext subjectAltName=DNS:localhost,DNS:nginx -addext extendedKeyUsage=serverAuth \
    -addext basicConstraints=critical,CA:FALSE -addext keyUsage=critical,digitalSignature \
    -keyout /tls/lab.key -out /tls/lab.crt > "${log}" 2>&1 \
    || die_with_log "${log}" "Creating nginx's certificate failed (log: .lab/logs/certificate.log)."
  chmod 600 "${dir}/lab.key"
}

cmd_stop() {
  compose stop
}

cmd_reset() {
  # Gone first, so a reset that fails halfway still gets a new token and SSO
  # setup on the next start.
  rm -f "$(sso_marker)" "$(token_file)" "$(search_record)"
  compose down -v --remove-orphans
  # The shared files belong to UID 2000, which a host user can't delete on Linux.
  if [[ -d "${LAB_DIR}/data" ]]; then
    docker run --rm --platform linux/amd64 -v "${LAB_DIR}/data:/data" "$(node_base_image)" \
      find /data -mindepth 1 -delete || die "Clearing ${LAB_DIR}/data failed."
  fi
  rm -f "$(state_file)"
  rm -rf "${LAB_DIR}/.lab/logs"
  say "Lab reset. Downloads and nginx's certificate in .cache/ were kept."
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

# Trusts nginx's certificate for this user, so browsers stop warning. Opt-in,
# because it changes the host's trust store.
cmd_trust() {
  local cert
  cert="$(tls_dir)/lab.crt"
  [[ -f "${cert}" ]] || die "There is no certificate yet. Run ./lab start first."
  if [[ "$(uname -s)" == Darwin ]]; then
    say "Adding ${cert} to your login keychain, trusted for TLS only. macOS asks for your password."
    security add-trusted-cert -r trustRoot -p ssl -k "${HOME}/Library/Keychains/login.keychain-db" "${cert}" \
      || die "Adding the certificate to the keychain failed."
    say "Done. Safari and Chrome trust https://localhost:${MATTERMOST_PORT} now; restart them if they are open. Firefox has its own store, see the README."
  else
    cat <<EOF
./lab trust only changes the macOS keychain. On Linux, trust the certificate in
your browser's own store, for example for Chrome and Chromium:

  certutil -d sql:\${HOME}/.pki/nssdb -A -t P,, -n mattermost-lab -i ${cert}

The certificate is ${cert}. See the README for Firefox.
EOF
  fi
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
Mattermost  https://localhost:${MATTERMOST_PORT}  (sysadmin / Sys@dmin-sample1)
            http://localhost:${MATTERMOST_HTTP_PORT} redirects there
EOF
  if [[ -s "$(token_file)" ]]; then
    echo "            sysadmin token: $(cat "$(token_file)")"
  fi
  cat <<EOF
Grafana     http://localhost:${GRAFANA_PORT}  (admin / ${GRAFANA_ADMIN_PASSWORD})
Prometheus  http://localhost:${PROMETHEUS_PORT}
Inbucket    http://localhost:${INBUCKET_PORT}  (every email Mattermost sends)
Keycloak    http://localhost:${KEYCLOAK_PORT}/admin/master/console/#/lab  (admin / ${KEYCLOAK_ADMIN_PASSWORD})
            edits the LDAP directory; users and groups are in the README
EOF
  if [[ -n "${SEARCH_ENGINE}" ]]; then
    echo "Search      ${SEARCH_ENGINE} ${SEARCH_VERSION}  (System Console > Environment > Elasticsearch)"
  fi
}
