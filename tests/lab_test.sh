#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lab-test.XXXXXX")" && pwd)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

# Prints N distinct free ports on 127.0.0.1.
free_ports() {
  python3 -c 'import socket, sys
socks = [socket.socket() for _ in range(int(sys.argv[1]))]
for s in socks: s.bind(("127.0.0.1", 0))
print(*(s.getsockname()[1] for s in socks))' "$1"
}

new_lab() {
  LAB="${WORK}/lab-$((PASS + FAIL))"
  mkdir -p "${LAB}/images/node" "${LAB}/license" "${LAB}/bin"
  cp -R "${REPO_DIR}/lab" "${REPO_DIR}/lib" "${REPO_DIR}/config" "${REPO_DIR}/lab.env.example" "${REPO_DIR}/compose.yaml" "${LAB}/"
  cp "${REPO_DIR}/images/node/Dockerfile" "${LAB}/images/node/"
  CALLS="${LAB}/docker-calls"
  : > "${CALLS}"
  cat > "${LAB}/bin/docker" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "${CALLS}"
case "\$*" in
  *" build --quiet elasticsearch"|*" build --quiet opensearch") echo "built with SEARCH_VERSION=\${SEARCH_VERSION}" >> "${CALLS}" ;;
  "info --format {{.MemTotal}}") echo "\${FAKE_MEM:-17179869184}" ;;
  run*"uname -m") echo x86_64 ;;
  "network ls -q") echo net1 ;;
  "network inspect"*) printf '%b' "\${FAKE_NETWORKS:-bridge 172.17.0.0/16\n}" ;;
  *"systemctl is-system-running") echo running ;;
  *"/api/v4/users/username/sysadmin") echo '{"username":"sysadmin"}' ;;
  *"config get ElasticsearchSettings.Backend") echo "\"\${FAKE_BACKEND:-elasticsearch}\"" ;;
  *"config set ElasticsearchSettings.Backend"*) [[ -z "\${FAKE_SEARCH_FAIL:-}" ]] || { echo "search settings refused" >&2; exit 1; } ;;
  *'{"type":"elasticsearch_post_indexing"}'*) echo '{"id":"bulkjob","type":"elasticsearch_post_indexing","status":"pending"}' ;;
  *"config set EmailSettings.SMTPServer"*) [[ -z "\${FAKE_EMAIL_FAIL:-}" ]] || { echo "email settings refused" >&2; exit 1; } ;;
  *"config set LdapSettings.LdapServer"*) [[ -z "\${FAKE_LDAP_FAIL:-}" ]] || { echo "ldap settings refused" >&2; exit 1; } ;;
  *"python3 - groups") [[ -z "\${FAKE_GROUPS_FAIL:-}" ]] || { echo "group link refused" >&2; exit 1; } ;;
  *"python3 - idp-certificate") [[ -z "\${FAKE_CERT_FAIL:-}" ]] || { echo "certificate refused" >&2; exit 1; } ;;
  *"token generate sysadmin lab") echo 'WARN[0000] a compose warning: on stderr' >&2; echo "\${FAKE_TOKEN_OUT:-a1b2c3d4e5f6g7h8i9j0k1l2m3: lab}" ;;
  *"--entrypoint openssl"*) for a in "\$@"; do case "\${a}" in *:/tls) touch "\${a%:/tls}/lab.crt" "\${a%:/tls}/lab.key" ;; esac; done ;;
  *"for f; do"*) for a in "\$@"; do case "\${a}" in *.lab-probe-*) echo "\${a##*.lab-probe-}" ;; esac; done ;;
esac
exit 0
EOF
  chmod +x "${LAB}/bin/docker"
  mkdir -p "${LAB}/parthenon"
  touch "${LAB}/parthenon/install.sh"
  printf '#!/bin/sh\necho "security $*" >> "%s"\n' "${CALLS}" > "${LAB}/bin/security"
  # shellcheck disable=SC2016  # expanded by the fake uname, not here
  printf '#!/bin/sh\necho "${FAKE_UNAME:-Darwin}"\n' > "${LAB}/bin/uname"
  chmod +x "${LAB}/bin/security" "${LAB}/bin/uname"
  read -r MM_PORT HTTP_PORT GF_PORT PROM_PORT INBOX_PORT KC_PORT < <(free_ports 6)
  printf 'PARTHENON_DIR=%s\nMATTERMOST_PORT=%s\nMATTERMOST_HTTP_PORT=%s\nGRAFANA_PORT=%s\nPROMETHEUS_PORT=%s\nINBUCKET_PORT=%s\nKEYCLOAK_PORT=%s\n' \
    "${LAB}/parthenon" "${MM_PORT}" "${HTTP_PORT}" "${GF_PORT}" "${PROM_PORT}" "${INBOX_PORT}" "${KC_PORT}" > "${LAB}/lab.env"
}

# A state file as an existing lab wrote it.
seed_state() {
  seed_pre_https_state "$1"
  echo "MATTERMOST_HTTP_PORT=${HTTP_PORT}" >> "${LAB}/.lab/state.env"
}

# A state file as a lab created before HTTPS wrote it: no MATTERMOST_HTTP_PORT.
seed_pre_https_state() {
  mkdir -p "${LAB}/.lab"
  printf 'MATTERMOST_VERSION=%s\nMATTERMOST_SERVICE_ENVIRONMENT=production\nLAB_SUBNET=172.29.86.0/24\nMATTERMOST_PORT=%s\nGRAFANA_PORT=%s\nPROMETHEUS_PORT=%s\nDB_PASSWORD=%s\nGRAFANA_ADMIN_PASSWORD=%s\n' \
    "$1" "${MM_PORT}" "${GF_PORT}" "${PROM_PORT}" "$(printf mattermost-lab-db | cksum | cut -d' ' -f1)" "$(printf admin | cksum | cut -d' ' -f1)" \
    > "${LAB}/.lab/state.env"
}

# The search engine and version a lab last set Mattermost up with.
seed_search_record() { mkdir -p "${LAB}/.lab"; echo "$1" > "${LAB}/.lab/search.env"; }

add_license() { echo "license" > "${LAB}/license/${1:-mattermost.mattermost-license}"; }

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
# Line number of the first call that matches.
line_of() { grep -n -- "$1" "${CALLS}" | head -1 | cut -d: -f1; }
valid_json() { python3 -m json.tool "$1" >/dev/null; }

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

new_lab
add_license
printf 'NODE_COUNT=3\nMATTERMOST_VERSION=12.1.0\n' >> "${LAB}/lab.env"
run_lab start
check "three nodes: start succeeds" test "${RC}" -eq 0
nodes="${LAB}/.lab/compose.nodes.yml"
check "three nodes: three node services" test "$(count_lines "${nodes}" '^  mm-app-[0-9]*:$')" -eq 3
check "three nodes: consecutive static addresses" \
  test "$(grep 'ipv4_address' "${nodes}" | awk '{print $2}' | tr '\n' ' ')" == "172.29.86.101 172.29.86.102 172.29.86.103 "
check "three nodes: hostnames match service names" test "$(count_lines "${nodes}" 'hostname: mm-app-[123]$')" -eq 3
for target in mattermost:8067 node:9100 otelcol:8888; do
  job="${target%%:*}"
  t="${LAB}/.lab/prometheus/targets/${job}.json"
  check "three nodes: ${job} targets are valid JSON" valid_json "${t}"
  check "three nodes: ${job} targets name mm-app-1..3" \
    test "$(python3 -c 'import json,sys; print(" ".join(t["labels"]["instance"] for t in json.load(open(sys.argv[1]))))' "${t}")" == "mm-app-1 mm-app-2 mm-app-3"
  check "three nodes: ${job} targets use port ${target#*:}" grep -q "\"172.29.86.103:${target#*:}\"" "${t}"
done
up="${LAB}/.lab/nginx/upstreams.conf"
check "three nodes: nginx has three upstream servers" test "$(count_lines "${up}" '^    server 172.29.86.10[123]:8065 max_fails=0;$')" -eq 3
check "three nodes: nginx maps each address to its node" \
  test "$(count_lines "${up}" '"172.29.86.10\([123]\):8065" mm-app-\1;')" -eq 3
check "three nodes: app nodes started without recreating" grep -q "up -d --no-recreate mm-app-1 mm-app-2 mm-app-3" "${CALLS}"
check "three nodes: nginx reloaded" grep -q "exec -T nginx nginx -s reload" "${CALLS}"
check "three nodes: state recorded" grep -qx "MATTERMOST_VERSION=12.1.0" "${LAB}/.lab/state.env"

new_lab
add_license
echo "NODE_COUNT=1" >> "${LAB}/lab.env"
run_lab start
check "one node: start succeeds" test "${RC}" -eq 0
check "one node: one node service" test "$(count_lines "${LAB}/.lab/compose.nodes.yml" '^  mm-app-[0-9]*:$')" -eq 1
check "one node: one upstream server" test "$(count_lines "${LAB}/.lab/nginx/upstreams.conf" '^    server ')" -eq 1
check "one node: targets are valid JSON" valid_json "${LAB}/.lab/prometheus/targets/node.json"

new_lab
add_license
seed_state 11.11.4
echo "MATTERMOST_VERSION=12.1.0" >> "${LAB}/lab.env"
run_lab start
check "changed version: start fails" test "${RC}" -ne 0
check "changed version: says to reset" contains "${OUT}" "./lab reset"
check "changed version: names the setting" contains "${OUT}" "MATTERMOST_VERSION"
check "changed version: nothing started" test "$(count_lines "${CALLS}" ' up -d')" -eq 0

new_lab
add_license
seed_pre_https_state 12.1.0
run_lab start
check "pre-HTTPS lab: start fails" test "${RC}" -ne 0
check "pre-HTTPS lab: says to reset" contains "${OUT}" "./lab reset"
check "pre-HTTPS lab: says why" contains "${OUT}" "before the lab served Mattermost over HTTPS"
check "pre-HTTPS lab: nothing started" test "$(count_lines "${CALLS}" ' up -d')" -eq 0

new_lab
add_license
seed_state 11.11.4
run_lab start
check "changed version on an HTTPS lab: names the setting, not HTTPS" \
  test "${OUT}" != "${OUT/MATTERMOST_VERSION/}" -a "${OUT}" == "${OUT/before the lab served/}"

new_lab
add_license
seed_state 12.1.0
echo "MATTERMOST_HTTP_PORT=$(free_ports 1)" >> "${LAB}/lab.env"
run_lab start
check "changed redirect port: start fails" test "${RC}" -ne 0
check "changed redirect port: names the setting" contains "${OUT}" "MATTERMOST_HTTP_PORT: lab has ${HTTP_PORT}"

new_lab
add_license
echo "MATTERMOST_HTTP_PORT=abc" >> "${LAB}/lab.env"
run_lab start
check "invalid redirect port: start fails" test "${RC}" -ne 0
check "invalid redirect port: names the setting" contains "${OUT}" "MATTERMOST_HTTP_PORT must be a port number"

new_lab
add_license
run_lab start
check "first start: succeeds" test "${RC}" -eq 0
check "first start: no tarball settings without a build" \
  test "$(count_lines "${LAB}/.lab/answers/mm-app-1.yml" 'mattermost_tarball\|mattermost_sha256')" -eq 0
check "first start: pins the release" grep -q '^mattermost_version: "' "${LAB}/.lab/answers/mm-app-1.yml"
check "first start: turns on personal access tokens before making the token" \
  test "$(grep -n 'config set ServiceSettings.EnableUserAccessTokens true' "${CALLS}" | cut -d: -f1)" \
    -lt "$(grep -n 'token generate sysadmin lab' "${CALLS}" | cut -d: -f1)"
email_settings=(
  "EmailSettings.SMTPServer inbucket"
  "EmailSettings.SMTPPort 10025"
  "EmailSettings.SendEmailNotifications true"
  "EmailSettings.EnableSMTPAuth false"
  "EmailSettings.ConnectionSecurity "
  "ServiceSettings.EnableEmailInvitations true"
)
for setting in "${email_settings[@]}"; do
  check "first start: sets ${setting% *} for the inbox" grep -q -- "mm-app-1 .*mmctl --local config set ${setting}\$" "${CALLS}"
done
check "first start: sets email after the token and before the cluster check" \
  test "$(grep -n 'token generate sysadmin lab' "${CALLS}" | cut -d: -f1)" \
    -lt "$(grep -n 'config set EmailSettings.SMTPServer' "${CALLS}" | cut -d: -f1)" \
    -a "$(grep -n 'config set ServiceSettings.EnableEmailInvitations' "${CALLS}" | cut -d: -f1)" \
    -lt "$(grep -n 'python3 - mm-app-1' "${CALLS}" | cut -d: -f1)"
token="${LAB}/.lab/sysadmin.token"
check "first start: saves only the token" test "$(cat "${token}" 2>/dev/null)" == "a1b2c3d4e5f6g7h8i9j0k1l2m3"
check "first start: the token file is private" test -n "$(find "${token}" -perm 600 2>/dev/null)"
check "first start: prints the token" contains "${OUT}" "a1b2c3d4e5f6g7h8i9j0k1l2m3"
check "first start: starts the inbox" grep -q "up -d --remove-orphans .*inbucket" "${CALLS}"
check "first start: starts the directory and Keycloak" grep -q "up -d --remove-orphans .*openldap keycloak" "${CALLS}"
check "first start: sets up SSO after the token and before the cluster check" \
  test "$(line_of 'token generate sysadmin lab')" -lt "$(line_of 'python3 - keycloak')" \
    -a "$(line_of 'python3 - groups')" -lt "$(line_of 'python3 - mm-app-1')"
check "first start: syncs Keycloak before setting LDAP" test "$(line_of 'python3 - keycloak')" -lt "$(line_of 'config set LdapSettings.LdapServer')"
check "first start: turns LDAP on after its fields" \
  test "$(line_of 'config set LdapSettings.LastNameAttribute')" -lt "$(line_of 'config set LdapSettings.Enable true')"
check "first start: turns SAML on after uploading the certificate" \
  test "$(line_of 'python3 - idp-certificate')" -lt "$(line_of 'config set SamlSettings.Enable true')"
check "first start: links the group after SAML is on" \
  test "$(line_of 'config set SamlSettings.Enable true')" -lt "$(line_of 'python3 - groups')"
check "first start: SAML names Keycloak's host port" \
  grep -q "config set SamlSettings.IdpURL http://localhost:${KC_PORT}/realms/lab/protocol/saml$" "${CALLS}"
check "first start: SAML comes back to Mattermost's host port" \
  grep -q "config set SamlSettings.AssertionConsumerServiceURL https://localhost:${MM_PORT}/login/sso/saml$" "${CALLS}"
check "first start: the SSO steps get sysadmin's token" grep -q "MM_TOKEN=a1b2c3d4e5f6g7h8i9j0k1l2m3 python3 - groups" "${CALLS}"
check "first start: marks SSO as set up" test -f "${LAB}/.lab/sso.done"
check "first start: records the Keycloak port" grep -qx "KEYCLOAK_PORT=${KC_PORT}" "${LAB}/.lab/state.env"
check "first start: prints the Keycloak URL" contains "${OUT}" "http://localhost:${KC_PORT}/admin/master/console/#/lab"
check "first start: records the redirect port" grep -qx "MATTERMOST_HTTP_PORT=${HTTP_PORT}" "${LAB}/.lab/state.env"
check "first start: makes the certificate once" test "$(count_lines "${CALLS}" 'entrypoint openssl nginx req')" -eq 1
check "first start: the certificate is not a CA" grep -q 'entrypoint openssl.*basicConstraints=critical,CA:FALSE' "${CALLS}"
check "first start: the certificate goes to .cache/tls" grep -q -- "-v ${LAB}/.cache/tls:/tls" "${CALLS}"
check "first start: makes the certificate before starting containers" \
  test "$(grep -n 'entrypoint openssl' "${CALLS}" | cut -d: -f1)" -lt "$(grep -n ' up -d' "${CALLS}" | head -1 | cut -d: -f1)"
check "first start: prints the HTTPS URL" contains "${OUT}" "https://localhost:${MM_PORT}"
check "first start: prints the inbox URL" contains "${OUT}" "http://localhost:${INBOX_PORT}"
check "first start: prints the redirect port" contains "${OUT}" "http://localhost:${HTTP_PORT} redirects"
redirect="${LAB}/.lab/nginx/redirect.conf"
check "first start: redirect listens on 80" grep -qx '    listen 80;' "${redirect}"
check "first start: redirect points at MATTERMOST_PORT" \
  grep -qxF "        return 301 https://localhost:${MM_PORT}\$request_uri;" "${redirect}"
: > "${CALLS}"
run_lab start
check "second start: keeps the certificate" test "$(count_lines "${CALLS}" 'entrypoint openssl')" -eq 0
check "second start: keeps the token" test "$(count_lines "${CALLS}" 'token generate')" -eq 0
check "second start: sets the email settings again" test "$(count_lines "${CALLS}" 'config set EmailSettings\.\|config set ServiceSettings.EnableEmailInvitations')" -eq 6
check "second start: leaves the SSO settings alone" test "$(count_lines "${CALLS}" 'config set LdapSettings\|config set SamlSettings\|python3 - keycloak\|python3 - groups')" -eq 0
check "second start: says SSO is set up" contains "${OUT}" "SSO already set up"
rm "${LAB}/.cache/tls/lab.key"
: > "${CALLS}"
run_lab start
check "key missing: makes the certificate again" test "$(count_lines "${CALLS}" 'entrypoint openssl')" -eq 1
run_lab status
check "status: prints the inbox URL" contains "${OUT}" "http://localhost:${INBOX_PORT}"
check "status: prints the Keycloak URL" contains "${OUT}" "http://localhost:${KC_PORT}/admin/master/console/#/lab"
run_lab reset
check "reset: succeeds" test "${RC}" -eq 0
check "reset: keeps the certificate" test -f "${LAB}/.cache/tls/lab.crt" -a -f "${LAB}/.cache/tls/lab.key"
check "reset: deletes the token" test ! -e "${token}"
check "reset: forgets that SSO was set up" test ! -e "${LAB}/.lab/sso.done"
: > "${CALLS}"
run_lab start
check "start after reset: reuses the certificate" test "$(count_lines "${CALLS}" 'entrypoint openssl')" -eq 0
run_lab trust
check "trust on macOS: succeeds" test "${RC}" -eq 0
check "trust on macOS: adds the certificate to the login keychain for TLS" \
  grep -qF "security add-trusted-cert -r trustRoot -p ssl -k ${HOME}/Library/Keychains/login.keychain-db ${LAB}/.cache/tls/lab.crt" "${CALLS}"
: > "${CALLS}"
FAKE_UNAME=Linux run_lab trust
check "trust elsewhere: succeeds" test "${RC}" -eq 0
check "trust elsewhere: leaves the trust store alone" test "$(count_lines "${CALLS}" '^security')" -eq 0
check "trust elsewhere: names the certificate" contains "${OUT}" "${LAB}/.cache/tls/lab.crt"
check "first start: no password in the state file" test "$(count_lines "${LAB}/.lab/state.env" 'mattermost-lab-db')" -eq 0
echo "DB_PASSWORD=new-db-secret" >> "${LAB}/lab.env"
run_lab start
check "changed password: start fails" test "${RC}" -ne 0
check "changed password: names the setting" contains "${OUT}" "DB_PASSWORD changed"
check "changed password: doesn't print it" test "${OUT}" == "${OUT/new-db-secret/}"

new_lab
add_license
FAKE_TOKEN_OUT="something else: lab" run_lab start
check "no token from mmctl: start fails" test "${RC}" -ne 0
check "no token from mmctl: says so" contains "${OUT}" "mmctl printed no token for sysadmin"
check "no token from mmctl: saves nothing" test ! -e "${LAB}/.lab/sysadmin.token"

new_lab
add_license
FAKE_EMAIL_FAIL=1 run_lab start
check "email settings refused: start fails" test "${RC}" -ne 0
check "email settings refused: points at the log" contains "${OUT}" ".lab/logs/email.log"
check "email settings refused: shows the log" contains "${OUT}" "email settings refused"

new_lab
add_license
FAKE_LDAP_FAIL=1 run_lab start
check "LDAP settings refused: start fails" test "${RC}" -ne 0
check "LDAP settings refused: points at the log" contains "${OUT}" ".lab/logs/sso.log"
check "LDAP settings refused: shows the log" contains "${OUT}" "ldap settings refused"
check "LDAP settings refused: SSO not marked as set up" test ! -e "${LAB}/.lab/sso.done"

new_lab
add_license
FAKE_CERT_FAIL=1 run_lab start
check "certificate refused: start fails" test "${RC}" -ne 0
check "certificate refused: names the step" contains "${OUT}" "step 'idp-certificate'"
check "certificate refused: SAML stays off" test "$(count_lines "${CALLS}" 'config set SamlSettings.Enable true')" -eq 0
check "certificate refused: SSO not marked as set up" test ! -e "${LAB}/.lab/sso.done"

new_lab
add_license
FAKE_GROUPS_FAIL=1 run_lab start
check "group link refused: start fails" test "${RC}" -ne 0
check "group link refused: names the step" contains "${OUT}" "step 'groups'"
check "group link refused: SSO not marked as set up" test ! -e "${LAB}/.lab/sso.done"
: > "${CALLS}"
run_lab start
check "start after a failed SSO setup: succeeds" test "${RC}" -eq 0
check "start after a failed SSO setup: runs the setup again" grep -q "python3 - groups" "${CALLS}"
check "start after a failed SSO setup: marks SSO as set up" test -f "${LAB}/.lab/sso.done"

new_lab
add_license
echo "SEARCH_ENGINE=solr" >> "${LAB}/lab.env"
run_lab start
check "unknown search engine: start fails" test "${RC}" -ne 0
check "unknown search engine: names the allowed values" contains "${OUT}" "SEARCH_ENGINE must be empty, elasticsearch or opensearch"
check "unknown search engine: nothing started" test "$(count_lines "${CALLS}" ' up -d')" -eq 0

new_lab
add_license
printf 'SEARCH_ENGINE=opensearch\nSEARCH_VERSION=2.x\n' >> "${LAB}/lab.env"
run_lab start
check "malformed search version: start fails" test "${RC}" -ne 0
check "malformed search version: shows the format" contains "${OUT}" "SEARCH_VERSION must look like"

new_lab
add_license
run_lab start
check "search off: no engine started" test "$(count_lines "${CALLS}" 'up -d elasticsearch\|up -d opensearch\|build --quiet elasticsearch\|build --quiet opensearch')" -eq 0
check "search off: no engine removed" test "$(count_lines "${CALLS}" 'rm -sf elasticsearch')" -eq 0
check "search off: no search target" test "$(tr -d ' \n' < "${LAB}/.lab/prometheus/targets/search.json")" == "[]"

new_lab
add_license
echo "SEARCH_ENGINE=elasticsearch" >> "${LAB}/lab.env"
run_lab start
check "Elasticsearch: start succeeds" test "${RC}" -eq 0
check "Elasticsearch: builds the default version" grep -qx "built with SEARCH_VERSION=8.19.26" "${CALLS}"
check "Elasticsearch: starts the engine and its exporter" grep -q " up -d elasticsearch search-exporter$" "${CALLS}"
check "Elasticsearch: starts it before the app nodes" test "$(line_of 'up -d elasticsearch')" -lt "$(line_of 'up -d --no-recreate mm-app-1')"
check "Elasticsearch: the search target names the exporter" \
  test "$(python3 -c 'import json,sys; t=json.load(open(sys.argv[1]))[0]; print(t["targets"][0], t["labels"]["instance"])' "${LAB}/.lab/prometheus/targets/search.json")" == "search-exporter:9114 elasticsearch"
check "Elasticsearch: a change of engine needs no reset" test "$(count_lines "${LAB}/.lab/state.env" SEARCH)" -eq 0

new_lab
add_license
printf 'SEARCH_ENGINE=elasticsearch\nSEARCH_VERSION=7.17.25\n' >> "${LAB}/lab.env"
run_lab start
check "unsupported search version: start succeeds" test "${RC}" -eq 0
check "unsupported search version: builds it" grep -qx "built with SEARCH_VERSION=7.17.25" "${CALLS}"

new_lab
add_license
seed_search_record "elasticsearch 8.19.26"
echo "SEARCH_ENGINE=opensearch" >> "${LAB}/lab.env"
run_lab start
check "switch to OpenSearch: removes both engines and the exporter" grep -q " rm -sf elasticsearch opensearch search-exporter$" "${CALLS}"
check "switch to OpenSearch: deletes the Elasticsearch index" grep -q "volume rm -f mattermost-lab_elasticsearch-data" "${CALLS}"
check "switch to OpenSearch: starts OpenSearch after the removal" test "$(line_of 'rm -sf elasticsearch')" -lt "$(line_of 'up -d opensearch search-exporter')"
check "switch to OpenSearch: builds the OpenSearch default" grep -qx "built with SEARCH_VERSION=2.19.9" "${CALLS}"

new_lab
add_license
seed_search_record "opensearch 2.19.8"
printf 'SEARCH_ENGINE=opensearch\nSEARCH_VERSION=2.19.9\n' >> "${LAB}/lab.env"
run_lab start
check "new OpenSearch version: deletes the old index" grep -q "volume rm -f .*mattermost-lab_opensearch-data" "${CALLS}"
check "new OpenSearch version: starts the new one" grep -q " up -d opensearch search-exporter$" "${CALLS}"

new_lab
add_license
seed_search_record "opensearch 2.19.9"
echo "SEARCH_ENGINE=opensearch" >> "${LAB}/lab.env"
run_lab start
check "unchanged search: removes nothing" test "$(count_lines "${CALLS}" 'rm -sf elasticsearch\|volume rm')" -eq 0
check "unchanged search: starts the engine" grep -q " up -d opensearch search-exporter$" "${CALLS}"

new_lab
add_license
seed_search_record "opensearch 2.19.9"
run_lab start
check "search turned off: removes the engines and the exporter" grep -q " rm -sf elasticsearch opensearch search-exporter$" "${CALLS}"
check "search turned off: deletes the index" grep -q "volume rm -f .*mattermost-lab_opensearch-data" "${CALLS}"
check "search turned off: starts no engine" test "$(count_lines "${CALLS}" 'up -d opensearch\|up -d elasticsearch')" -eq 0
run_lab reset
check "reset: forgets the search engine" test ! -e "${LAB}/.lab/search.env"

new_lab
add_license
echo "SEARCH_ENGINE=opensearch" >> "${LAB}/lab.env"
run_lab start
check "first start with OpenSearch: succeeds" test "${RC}" -eq 0
check "first start with OpenSearch: turns indexing off before connecting" \
  test "$(line_of 'config set ElasticsearchSettings.EnableIndexing false')" -lt "$(line_of 'config set ElasticsearchSettings.Backend opensearch')"
for setting in "Backend opensearch" "ConnectionURL http://opensearch:9200" "Username " "Password " "Sniff false"; do
  check "first start with OpenSearch: sets ${setting% *}" grep -q -- "mm-app-1 .*mmctl --local config set ElasticsearchSettings.${setting}\$" "${CALLS}"
done
check "first start with OpenSearch: restarts every node, one at a time" \
  test "$(grep -o 'mm-app-[0-9] systemctl restart mattermost' "${CALLS}" | tr '\n' ' ')" == "mm-app-1 systemctl restart mattermost mm-app-2 systemctl restart mattermost "
check "first start with OpenSearch: restarts after connecting and before turning indexing on" \
  test "$(line_of 'config set ElasticsearchSettings.Sniff false')" -lt "$(line_of 'systemctl restart mattermost')" \
    -a "$(grep -n 'systemctl restart mattermost' "${CALLS}" | tail -1 | cut -d: -f1)" -lt "$(line_of 'config set ElasticsearchSettings.EnableIndexing true')"
for setting in EnableIndexing EnableSearching EnableAutocomplete; do
  check "first start with OpenSearch: turns ${setting} on" grep -q "config set ElasticsearchSettings.${setting} true$" "${CALLS}"
done
check "first start with OpenSearch: waits for Mattermost's templates before the bulk index" \
  test "$(line_of 'config set ElasticsearchSettings.EnableAutocomplete true')" -lt "$(line_of '_index_template')" \
    -a "$(line_of '_index_template')" -lt "$(line_of 'elasticsearch_post_indexing')"
check "first start with OpenSearch: queues the bulk index" grep -q 'elasticsearch_post_indexing' "${CALLS}"
check "first start with OpenSearch: sets up search after SSO and before the cluster check" \
  test "$(line_of 'python3 - groups')" -lt "$(line_of 'config set ElasticsearchSettings.Backend')" \
    -a "$(line_of 'elasticsearch_post_indexing')" -lt "$(line_of 'python3 - mm-app-1')"
check "first start with OpenSearch: records the engine" test "$(cat "${LAB}/.lab/search.env")" == "opensearch 2.19.9"
check "first start with OpenSearch: prints the engine" contains "${OUT}" "Search      opensearch 2.19.9"
run_lab status
check "status with OpenSearch: prints the engine" contains "${OUT}" "Search      opensearch 2.19.9"
: > "${CALLS}"
run_lab start
check "second start with OpenSearch: leaves the search settings alone" test "$(count_lines "${CALLS}" 'ElasticsearchSettings')" -eq 0
check "second start with OpenSearch: queues no bulk index" test "$(count_lines "${CALLS}" 'elasticsearch_post_indexing')" -eq 0
check "second start with OpenSearch: restarts no node" test "$(count_lines "${CALLS}" 'systemctl restart')" -eq 0
echo "SEARCH_ENGINE=" >> "${LAB}/lab.env"
: > "${CALLS}"
run_lab start
for setting in EnableIndexing EnableSearching EnableAutocomplete; do
  check "search turned off: turns ${setting} off" grep -q "config set ElasticsearchSettings.${setting} false$" "${CALLS}"
done
check "search turned off: turns indexing off last" \
  test "$(line_of 'EnableSearching false')" -lt "$(line_of 'EnableIndexing false')"
check "search turned off: queues no bulk index" test "$(count_lines "${CALLS}" 'elasticsearch_post_indexing')" -eq 0
check "search turned off: forgets the engine" test ! -e "${LAB}/.lab/search.env"
: > "${CALLS}"
run_lab start
check "search off again: leaves the search settings alone" test "$(count_lines "${CALLS}" 'ElasticsearchSettings')" -eq 0

new_lab
add_license
echo "SEARCH_ENGINE=elasticsearch" >> "${LAB}/lab.env"
run_lab start
check "first start with Elasticsearch: restarts no node" test "$(count_lines "${CALLS}" 'systemctl restart')" -eq 0
check "first start with Elasticsearch: queues the bulk index" grep -q 'elasticsearch_post_indexing' "${CALLS}"
printf 'SEARCH_VERSION=9.2.0\n' >> "${LAB}/lab.env"
: > "${CALLS}"
run_lab start
check "new Elasticsearch version: restarts no node" test "$(count_lines "${CALLS}" 'systemctl restart')" -eq 0
check "new Elasticsearch version: turns indexing off and on again" \
  test "$(line_of 'EnableIndexing false')" -lt "$(line_of 'EnableIndexing true')"
check "new Elasticsearch version: turns autocomplete and searching off before indexing" \
  test "$(line_of 'EnableAutocomplete false')" -lt "$(line_of 'EnableSearching false')" \
    -a "$(line_of 'EnableSearching false')" -lt "$(line_of 'EnableIndexing false')"
check "new Elasticsearch version: queues a new bulk index" grep -q 'elasticsearch_post_indexing' "${CALLS}"
echo "SEARCH_ENGINE=opensearch" >> "${LAB}/lab.env"
: > "${CALLS}"
FAKE_BACKEND=elasticsearch run_lab start
check "switch to OpenSearch: restarts the nodes" test "$(count_lines "${CALLS}" 'systemctl restart mattermost')" -eq 2

new_lab
add_license
echo "SEARCH_ENGINE=opensearch" >> "${LAB}/lab.env"
FAKE_SEARCH_FAIL=1 run_lab start
check "search settings refused: start fails" test "${RC}" -ne 0
check "search settings refused: points at the log" contains "${OUT}" ".lab/logs/search.log"
check "search settings refused: shows the log" contains "${OUT}" "search settings refused"
check "search settings refused: engine not recorded" test ! -e "${LAB}/.lab/search.env"

new_lab
add_license
FAKE_MEM=$((9 * 1024 * 1024 * 1024)) run_lab start
check "9 GB without search: no memory warning" test "${OUT}" == "${OUT/lab wants at least/}"
echo "SEARCH_ENGINE=elasticsearch" >> "${LAB}/lab.env"
FAKE_MEM=$((9 * 1024 * 1024 * 1024)) run_lab start
check "9 GB with search: warns about memory" contains "${OUT}" "the lab wants at least 10 GB"

new_lab
add_license
seed_state 12.1.0
printf 'NODE_COUNT=4\nMATTERMOST_VERSION=12.1.0\n' >> "${LAB}/lab.env"
run_lab start
check "changed node count: start succeeds" test "${RC}" -eq 0
check "changed node count: four node services" test "$(count_lines "${LAB}/.lab/compose.nodes.yml" '^  mm-app-[0-9]*:$')" -eq 4
check "lab from before the inbox: starts without a reset" contains "${OUT}" "Lab is up"
check "lab from before the inbox: records the inbox port" grep -qx "INBUCKET_PORT=${INBOX_PORT}" "${LAB}/.lab/state.env"
check "lab from before Keycloak: records the Keycloak port" grep -qx "KEYCLOAK_PORT=${KC_PORT}" "${LAB}/.lab/state.env"
check "lab from before Keycloak: sets up SSO" grep -q "config set SamlSettings.Enable true" "${CALLS}"

new_lab
add_license
seed_state 12.1.0
echo "KEYCLOAK_PORT=${KC_PORT}" >> "${LAB}/.lab/state.env"
printf 'MATTERMOST_VERSION=12.1.0\nKEYCLOAK_PORT=%s\n' "$(free_ports 1)" >> "${LAB}/lab.env"
run_lab start
check "changed Keycloak port: start fails" test "${RC}" -ne 0
check "changed Keycloak port: names the setting" contains "${OUT}" "KEYCLOAK_PORT: lab has ${KC_PORT}"

new_lab
add_license
seed_state 12.1.0
echo "INBUCKET_PORT=${INBOX_PORT}" >> "${LAB}/.lab/state.env"
printf 'MATTERMOST_VERSION=12.1.0\nINBUCKET_PORT=%s\n' "$(free_ports 1)" >> "${LAB}/lab.env"
run_lab start
check "changed inbox port: start fails" test "${RC}" -ne 0
check "changed inbox port: names the setting" contains "${OUT}" "INBUCKET_PORT: lab has ${INBOX_PORT}"

new_lab
add_license
echo "MATTERMOST_TARBALL=nowhere.tar.gz" >> "${LAB}/lab.env"
run_lab start
check "missing tarball: start fails" test "${RC}" -ne 0
check "missing tarball: names the path" contains "${OUT}" "${LAB}/nowhere.tar.gz"

new_lab
add_license
echo "build" > "${LAB}/build.tar.gz"
echo "MATTERMOST_TARBALL=build.tar.gz" >> "${LAB}/lab.env"
run_lab start
check "tarball, old Parthenon: start fails" test "${RC}" -ne 0
check "tarball, old Parthenon: says why" contains "${OUT}" "can't install a local build"
mkdir -p "${LAB}/parthenon/roles/artifacts/tasks"
touch "${LAB}/parthenon/roles/artifacts/tasks/tarball.yml"
run_lab start
sha="$( { sha256sum "${LAB}/build.tar.gz" 2>/dev/null || shasum -a 256 "${LAB}/build.tar.gz"; } | cut -d' ' -f1)"
answers="${LAB}/.lab/answers/mm-app-1.yml"
check "tarball: answers name the copy in the node" grep -qx "mattermost_tarball: \"/var/lib/mattermost-lab/builds/mattermost-${sha:0:12}.tar.gz\"" "${answers}"
check "tarball: answers carry its checksum" grep -qx "mattermost_sha256: \"${sha}\"" "${answers}"
check "tarball: no version pinned" grep -qx 'mattermost_version: ""' "${answers}"
check "tarball: installed nodes get the new build" contains "${OUT}" "installed with another build"

new_lab
add_license
port="$(free_ports 1)"
python3 -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(); time.sleep(30)' "${port}" &
listener=$!
sleep 1
echo "GRAFANA_PORT=${port}" >> "${LAB}/lab.env"
run_lab start
kill "${listener}" 2>/dev/null || true
wait "${listener}" 2>/dev/null || true
check "port in use: start fails" test "${RC}" -ne 0
check "port in use: names the port" contains "${OUT}" "${port}"
check "port in use: names the setting" contains "${OUT}" "GRAFANA_PORT"

new_lab
add_license
port="$(free_ports 1)"
python3 -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(); time.sleep(30)' "${port}" &
listener=$!
sleep 1
echo "MATTERMOST_HTTP_PORT=${port}" >> "${LAB}/lab.env"
run_lab start
kill "${listener}" 2>/dev/null || true
wait "${listener}" 2>/dev/null || true
check "redirect port in use: start fails" test "${RC}" -ne 0
check "redirect port in use: names the port" contains "${OUT}" "Port ${port} "
check "redirect port in use: names the setting" contains "${OUT}" "MATTERMOST_HTTP_PORT"

new_lab
add_license
port="$(free_ports 1)"
python3 -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(); time.sleep(30)' "${port}" &
listener=$!
sleep 1
echo "INBUCKET_PORT=${port}" >> "${LAB}/lab.env"
run_lab start
kill "${listener}" 2>/dev/null || true
wait "${listener}" 2>/dev/null || true
check "inbox port in use: start fails" test "${RC}" -ne 0
check "inbox port in use: names the port" contains "${OUT}" "Port ${port} "
check "inbox port in use: names the setting" contains "${OUT}" "INBUCKET_PORT"

new_lab
add_license
port="$(free_ports 1)"
python3 -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(); time.sleep(30)' "${port}" &
listener=$!
sleep 1
echo "KEYCLOAK_PORT=${port}" >> "${LAB}/lab.env"
run_lab start
kill "${listener}" 2>/dev/null || true
wait "${listener}" 2>/dev/null || true
check "Keycloak port in use: start fails" test "${RC}" -ne 0
check "Keycloak port in use: names the port" contains "${OUT}" "Port ${port} "
check "Keycloak port in use: names the setting" contains "${OUT}" "KEYCLOAK_PORT"

new_lab
add_license
export FAKE_NETWORKS='bridge 172.17.0.0/16\nother 172.29.0.0/16\n'
run_lab start
unset FAKE_NETWORKS
check "overlapping subnet: start fails" test "${RC}" -ne 0
check "overlapping subnet: names the network" contains "${OUT}" "'other'"

new_lab
add_license
export FAKE_NETWORKS='mattermost-lab_lab 172.29.86.0/24\nother 172.29.87.0/24\n'
run_lab start
unset FAKE_NETWORKS
check "own and neighbouring subnets: start succeeds" test "${RC}" -eq 0

new_lab
run_lab trust
check "trust before any start: fails" test "${RC}" -ne 0
check "trust before any start: says to start first" contains "${OUT}" "./lab start"
check "trust before any start: leaves the trust store alone" test "$(count_lines "${CALLS}" '^security')" -eq 0

new_lab
run_lab mmctl user list --all
check "mmctl: succeeds" test "${RC}" -eq 0
check "mmctl: runs local mode on the first node" \
  grep -q "exec -T -w /tmp -e MMCTL_LOCAL_SOCKET_PATH=/var/tmp/mattermost_local.socket mm-app-1 /opt/mattermost/bin/mmctl --local user list --all$" "${CALLS}"

cat > "${WORK}/dashboard_refs.py" <<'PY'
import json, sys
allowed = {"prometheus", "loki", "grafana", "-- Grafana --", "__expr__"}
text = open(sys.argv[1]).read()
bad = ["${DS_ placeholder"] if "${DS_" in text else []
def walk(node):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "datasource" and value is not None:
                uid = value.get("uid", "") if isinstance(value, dict) else value
                if uid not in allowed and not uid.startswith("$"):
                    bad.append(json.dumps(value))
            walk(value)
    elif isinstance(node, list):
        for item in node:
            walk(item)
walk(json.loads(text))
print("\n".join(sorted(set(bad))))
PY
dashboard_refs_ok() {
  OUT="$(python3 "${WORK}/dashboard_refs.py" "$1")"
  [[ -z "${OUT}" ]]
}

for f in "${REPO_DIR}"/config/grafana/dashboards/*/*.json; do
  check "dashboard ${f#"${REPO_DIR}"/config/grafana/dashboards/}: data sources resolve" dashboard_refs_ok "${f}"
done

echo
echo "${PASS} passed, ${FAIL} failed"
(( FAIL == 0 ))
