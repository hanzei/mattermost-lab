# shellcheck shell=bash

# The LDAP directory's base DN and admin password. Fixed: the directory, the
# Keycloak realm and Mattermost's LDAP settings all take them at creation.
LDAP_BASE_DN=dc=planetexpress,dc=test
LDAP_ADMIN_PASSWORD="admin"

# The search engine versions ./lab uses when SEARCH_VERSION is empty.
ELASTICSEARCH_DEFAULT_VERSION=8.19.26
OPENSEARCH_DEFAULT_VERSION=2.19.9

RESET_REQUIRED_SETTINGS="MATTERMOST_VERSION MATTERMOST_SERVICE_ENVIRONMENT LAB_SUBNET MATTERMOST_PORT MATTERMOST_HTTP_PORT GRAFANA_PORT PROMETHEUS_PORT INBUCKET_PORT KEYCLOAK_PORT DB_PASSWORD GRAFANA_ADMIN_PASSWORD KEYCLOAK_ADMIN_PASSWORD"

load_settings() {
  # shellcheck source=/dev/null
  . "${LAB_DIR}/lab.env.example"
  if [[ -f "${LAB_DIR}/lab.env" ]]; then
    # shellcheck source=/dev/null
    . "${LAB_DIR}/lab.env"
  fi
  validate_settings
  LAB_SUBNET_PREFIX="${LAB_SUBNET%.0/24}"
  export LAB_SUBNET_PREFIX DB_PASSWORD GRAFANA_ADMIN_PASSWORD MATTERMOST_PORT MATTERMOST_HTTP_PORT GRAFANA_PORT PROMETHEUS_PORT INBUCKET_PORT \
    KEYCLOAK_PORT KEYCLOAK_ADMIN_PASSWORD LDAP_BASE_DN LDAP_ADMIN_PASSWORD SEARCH_ENGINE SEARCH_VERSION
}

validate_settings() {
  if ! is_int "${NODE_COUNT}" || (( NODE_COUNT < 1 || NODE_COUNT > 50 )); then
    die "NODE_COUNT must be a number from 1 to 50, not '${NODE_COUNT}'."
  fi
  [[ "${MATTERMOST_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "MATTERMOST_VERSION must look like 12.1.0, not '${MATTERMOST_VERSION}'."
  [[ "${MATTERMOST_SERVICE_ENVIRONMENT}" == production || "${MATTERMOST_SERVICE_ENVIRONMENT}" == test ]] \
    || die "MATTERMOST_SERVICE_ENVIRONMENT must be production or test, not '${MATTERMOST_SERVICE_ENVIRONMENT}'."
  local p
  for p in MATTERMOST_PORT MATTERMOST_HTTP_PORT GRAFANA_PORT PROMETHEUS_PORT INBUCKET_PORT KEYCLOAK_PORT; do
    if ! is_int "${!p}" || (( ${!p} < 1 || ${!p} > 65535 )); then
      die "${p} must be a port number, not '${!p}'."
    fi
  done
  if ! [[ "${LAB_SUBNET}" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.0/24$ ]] \
     || (( BASH_REMATCH[1] > 255 || BASH_REMATCH[2] > 255 || BASH_REMATCH[3] > 255 )); then
    die "LAB_SUBNET must be a /24 like 172.29.86.0/24, not '${LAB_SUBNET}'."
  fi
  if [[ -n "${MATTERMOST_TARBALL}" ]]; then
    [[ "${MATTERMOST_TARBALL}" == /* ]] || MATTERMOST_TARBALL="${LAB_DIR}/${MATTERMOST_TARBALL}"
    [[ -f "${MATTERMOST_TARBALL}" ]] \
      || die "MATTERMOST_TARBALL is set to '${MATTERMOST_TARBALL}', but there is no file there."
  fi
  case "${SEARCH_ENGINE}" in
    "") SEARCH_VERSION="" ;;
    elasticsearch) SEARCH_VERSION="${SEARCH_VERSION:-${ELASTICSEARCH_DEFAULT_VERSION}}" ;;
    opensearch) SEARCH_VERSION="${SEARCH_VERSION:-${OPENSEARCH_DEFAULT_VERSION}}" ;;
    *) die "SEARCH_ENGINE must be empty, elasticsearch or opensearch, not '${SEARCH_ENGINE}'." ;;
  esac
  [[ -z "${SEARCH_ENGINE}" || "${SEARCH_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "SEARCH_VERSION must look like 8.19.26, not '${SEARCH_VERSION}'."
  [[ -z "${PARTHENON_DIR}" || -f "${PARTHENON_DIR}/install.sh" ]] \
    || die "PARTHENON_DIR is set to '${PARTHENON_DIR}', but there is no install.sh there."
  return 0
}

is_int() { [[ "$1" =~ ^[0-9]+$ ]]; }

state_file() { echo "${LAB_DIR}/.lab/state.env"; }

# Postgres, Grafana and Keycloak take their passwords only when their data is first
# created, so the state file records a checksum of each, never the value.
state_value() {
  case "$1" in
    *PASSWORD) printf '%s' "${!1}" | cksum | cut -d' ' -f1 ;;
    *) printf '%s' "${!1}" ;;
  esac
}

check_state() {
  local file name recorded current changed=""
  file="$(state_file)"
  [[ -f "${file}" ]] || return 0
  # MATTERMOST_HTTP_PORT came with HTTPS, so a lab without it predates HTTPS.
  grep -q "^MATTERMOST_HTTP_PORT=" "${file}" \
    || die "This lab was created before the lab served Mattermost over HTTPS and can't be moved over in place.\nRun ./lab reset first (it deletes the lab's data)."
  for name in ${RESET_REQUIRED_SETTINGS}; do
    # A lab recorded before this setting was tracked has no line for it.
    grep -q "^${name}=" "${file}" || continue
    recorded="$(sed -n "s/^${name}=//p" "${file}")"
    current="$(state_value "${name}")"
    [[ "${recorded}" == "${current}" ]] && continue
    case "${name}" in
      *PASSWORD) changed="${changed}  ${name} changed\n" ;;
      *) changed="${changed}  ${name}: lab has ${recorded:-nothing}, settings say ${current}\n" ;;
    esac
  done
  [[ -z "${changed}" ]] || die "These settings changed since the lab was created:\n${changed}Run ./lab reset first (it deletes the lab's data), or change them back."
}

write_state() {
  local name file
  file="$(state_file)"
  mkdir -p "$(dirname "${file}")"
  : > "${file}.tmp"
  for name in ${RESET_REQUIRED_SETTINGS}; do echo "${name}=$(state_value "${name}")" >> "${file}.tmp"; done
  mv "${file}.tmp" "${file}"
}
