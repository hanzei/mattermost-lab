# shellcheck shell=bash

LOCAL_SOCKET=/var/tmp/mattermost_local.socket
MMCTL=/opt/mattermost/bin/mmctl

finish_start() {
  phase_start "Waiting for every node to answer"
  wait_for_nodes
  phase_end

  phase_start "Seeding sample data"
  seed_sample_data
  create_token
  set_email_settings
  phase_end

  phase_start "Setting up SSO"
  setup_sso
  phase_end

  phase_start "Setting up search"
  setup_search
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
    || die_with_log "${log}" "Building the load generator failed (log: .lab/logs/loadtest.log)."
  # Creates the load's users, teams and channels; it does nothing once they exist.
  # It talks to node 1 alone, not through nginx: a user who joins a team on one
  # node while the other caches their session can stay locked out of that team
  # on the other node, and init then retries forever.
  local node1
  node1="$(node_name 1)"
  compose run --rm --no-deps --entrypoint sh loadtest -c \
    "sed -e 's#https://nginx#http://${node1}:8065#' -e 's#wss://nginx#ws://${node1}:8065#' /etc/loadtest/config.json > /tmp/init.json && exec ltagent init -c /tmp/init.json" \
    >> "${log}" 2>&1 \
    || die_with_log "${log}" "Preparing the load failed (log: .lab/logs/loadtest.log)."
  compose up -d loadtest >> "${log}" 2>&1 \
    || die_with_log "${log}" "Starting the load generator failed (log: .lab/logs/loadtest.log)."
}

local_api() { in_first curl -sS --max-time 10 --unix-socket "${LOCAL_SOCKET}" "http://localhost$1"; }

wait_for_nodes() {
  local i
  for (( i = 1; i <= NODE_COUNT; i++ )); do wait_for_node "${i}"; done
}

wait_for_node() {
  local ip deadline
  ip="$(node_ip "$1")"
  deadline=$(( $(date +%s) + 300 ))
  until in_first curl -fsS --max-time 5 -o /dev/null "http://${ip}:8065/api/v4/system/ping" 2>/dev/null; do
    (( $(date +%s) < deadline )) \
      || die "$(node_name "$1") didn't answer on ${ip}:8065 within 5 minutes. Look at its install log in .lab/logs/, or run: docker exec ${COMPOSE_PROJECT_NAME}-$(node_name "$1")-1 journalctl -u mattermost"
    sleep 5
  done
}

seed_sample_data() {
  if local_api /api/v4/users/username/sysadmin 2>/dev/null | grep -q '"username":"sysadmin"'; then
    echo "    sample data already there"
    return 0
  fi
  local log="${LAB_DIR}/.lab/logs/sampledata.log"
  in_first bash -c "cd /tmp && MMCTL_LOCAL_SOCKET_PATH=${LOCAL_SOCKET} ${MMCTL} --local sampledata --guests 0" > "${log}" 2>&1 \
    || die_with_log "${log}" "Generating sample data failed (log: .lab/logs/sampledata.log)."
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

token_file() { echo "${LAB_DIR}/.lab/sysadmin.token"; }

# One personal access token for sysadmin, for curl and scripts. ./lab reset
# deletes the file along with the database the token lives in. Tokens are turned
# on here rather than in Parthenon's answers so that labs installed before
# this get them too.
create_token() {
  local file log out token
  file="$(token_file)"
  [[ -s "${file}" ]] && return 0
  log="${LAB_DIR}/.lab/logs/token.log"
  in_first env MMCTL_LOCAL_SOCKET_PATH="${LOCAL_SOCKET}" "${MMCTL}" --local config set ServiceSettings.EnableUserAccessTokens true > "${log}" 2>&1 \
    || die_with_log "${log}" "Turning on personal access tokens failed (log: .lab/logs/token.log)."
  # Only stdout: warnings on stderr must not end up in the token.
  out="$(in_first env MMCTL_LOCAL_SOCKET_PATH="${LOCAL_SOCKET}" "${MMCTL}" --local token generate sysadmin lab 2>> "${log}")" \
    || die_with_log "${log}" "Creating a token for sysadmin failed (log: .lab/logs/token.log)."
  # mmctl prints "<token>: <description>"; a token is a 26-character Mattermost ID.
  token="${out%%:*}"
  [[ "${token}" =~ ^[a-z0-9]{26}$ ]] || die "mmctl printed no token for sysadmin: ${out}"
  (umask 077 && echo "${token}" > "${file}")
  echo "    token for sysadmin saved in .lab/sysadmin.token"
}

set_email_settings() {
  local log="${LAB_DIR}/.lab/logs/email.log" setting
  : > "${log}"
  for setting in \
    "EmailSettings.SMTPServer inbucket" \
    "EmailSettings.SMTPPort 10025" \
    "EmailSettings.SendEmailNotifications true" \
    "EmailSettings.EnableSMTPAuth false" \
    "EmailSettings.ConnectionSecurity " \
    "ServiceSettings.EnableEmailInvitations true"; do
    in_first env MMCTL_LOCAL_SOCKET_PATH="${LOCAL_SOCKET}" "${MMCTL}" --local config set "${setting%% *}" "${setting#* }" >> "${log}" 2>&1 \
      || die_with_log "${log}" "Pointing Mattermost's email at Inbucket failed (log: .lab/logs/email.log)."
  done
  echo "    email goes to Inbucket"
}

sso_marker() { echo "${LAB_DIR}/.lab/sso.done"; }
SSO_LOG=.lab/logs/sso.log

# LDAP login and group sync, and SAML login through Keycloak. Runs to the end
# once per lab, then leaves the settings to the System Console: re-applying
# them would undo changes made for a repro. Each part skips what already
# exists, so a start after a failure finishes the setup. ./lab reset deletes
# the marker along with the database.
setup_sso() {
  local setting
  if [[ -f "$(sso_marker)" ]]; then
    echo "    SSO already set up"
    return 0
  fi
  : > "${LAB_DIR}/${SSO_LOG}"
  sso_step keycloak
  # Mattermost checks the whole config on every set, so each Enable comes last.
  for setting in \
    "LdapSettings.LdapServer openldap" \
    "LdapSettings.LdapPort 389" \
    "LdapSettings.ConnectionSecurity " \
    "LdapSettings.BaseDN ${LDAP_BASE_DN}" \
    "LdapSettings.BindUsername uid=admin,${LDAP_BASE_DN}" \
    "LdapSettings.BindPassword ${LDAP_ADMIN_PASSWORD}" \
    "LdapSettings.UserFilter (objectClass=inetOrgPerson)" \
    "LdapSettings.GroupFilter (objectClass=groupOfNames)" \
    "LdapSettings.GroupDisplayNameAttribute cn" \
    "LdapSettings.GroupIdAttribute entryUUID" \
    "LdapSettings.IdAttribute entryUUID" \
    "LdapSettings.LoginIdAttribute uid" \
    "LdapSettings.UsernameAttribute uid" \
    "LdapSettings.EmailAttribute mail" \
    "LdapSettings.FirstNameAttribute givenName" \
    "LdapSettings.LastNameAttribute sn" \
    "LdapSettings.LoginFieldName Username" \
    "LdapSettings.Enable true" \
    "LdapSettings.EnableSync true" \
    "SamlSettings.IdpURL http://localhost:${KEYCLOAK_PORT}/realms/lab/protocol/saml" \
    "SamlSettings.IdpDescriptorURL http://localhost:${KEYCLOAK_PORT}/realms/lab" \
    "SamlSettings.ServiceProviderIdentifier mattermost" \
    "SamlSettings.AssertionConsumerServiceURL https://localhost:${MATTERMOST_PORT}/login/sso/saml" \
    "SamlSettings.Verify true" \
    "SamlSettings.Encrypt false" \
    "SamlSettings.SignRequest false" \
    "SamlSettings.IdAttribute id" \
    "SamlSettings.EmailAttribute email" \
    "SamlSettings.UsernameAttribute username" \
    "SamlSettings.FirstNameAttribute firstName" \
    "SamlSettings.LastNameAttribute lastName" \
    "SamlSettings.LoginButtonText Keycloak" \
    "SamlSettings.EnableSyncWithLdap true"; do
    sso_config_set "${setting%% *}" "${setting#* }"
  done
  # SAML is never on without the certificate that verifies Keycloak's assertions.
  sso_step idp-certificate
  sso_config_set SamlSettings.Enable true
  sso_step groups
  touch "$(sso_marker)"
}

sso_config_set() {
  in_first env MMCTL_LOCAL_SOCKET_PATH="${LOCAL_SOCKET}" "${MMCTL}" --local config set "$1" "$2" >> "${LAB_DIR}/${SSO_LOG}" 2>&1 \
    || die_with_log "${LAB_DIR}/${SSO_LOG}" "Setting $1 failed (log: ${SSO_LOG})."
}

sso_step() {
  local log="${LAB_DIR}/${SSO_LOG}" out
  out="$(in_first env KEYCLOAK_ADMIN_PASSWORD="${KEYCLOAK_ADMIN_PASSWORD}" MM_TOKEN="$(cat "$(token_file)")" \
    python3 - "$1" < "${LAB_DIR}/lib/sso_setup.py" 2>> "${log}")" \
    || die_with_log "${log}" "Setting up SSO failed at step '$1' (log: ${SSO_LOG})."
  echo "${out}" >> "${log}"
  [[ -z "${out}" ]] || echo "    ${out}"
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
