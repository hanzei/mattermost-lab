# shellcheck shell=bash

SEARCH_ENGINES="elasticsearch opensearch"

# The engine and version Mattermost was last set up with, as "<engine> <version>".
# The search setup writes it once it has finished; ./lab reset deletes it.
search_record() { echo "${LAB_DIR}/.lab/search.env"; }
recorded_search() { cat "$(search_record)" 2>/dev/null || true; }
wanted_search() { [[ -z "${SEARCH_ENGINE}" ]] || echo "${SEARCH_ENGINE} ${SEARCH_VERSION}"; }

# Brings up the engine lab.env names. When that isn't what Mattermost was last
# set up with, every engine and its index go first: a new engine or version
# starts from an empty index, which the search setup then fills.
start_search() {
  local log="${LAB_DIR}/.lab/logs/compose.log" engine
  if [[ "$(recorded_search)" != "$(wanted_search)" ]]; then
    # shellcheck disable=SC2086  # one argument per engine
    compose rm -sf ${SEARCH_ENGINES} search-exporter >> "${log}" 2>&1 \
      || die_with_log "${log}" "Removing the old search engine failed."
    for engine in ${SEARCH_ENGINES}; do
      docker volume rm -f "${COMPOSE_PROJECT_NAME}_${engine}-data" >> "${log}" 2>&1 \
        || die_with_log "${log}" "Deleting the ${engine} index failed."
    done
  fi
  [[ -n "${SEARCH_ENGINE}" ]] || return 0
  compose build --quiet "${SEARCH_ENGINE}" >> "${log}" 2>&1 \
    || die_with_log "${log}" "Building the ${SEARCH_ENGINE} ${SEARCH_VERSION} image failed. Check that the version exists."
  compose up -d "${SEARCH_ENGINE}" search-exporter >> "${log}" 2>&1 \
    || die_with_log "${log}" "Starting ${SEARCH_ENGINE} failed."
}

render_search_targets() {
  if [[ -z "${SEARCH_ENGINE}" ]]; then
    echo "[]"
  else
    printf '[\n  {"targets": ["search-exporter:9114"], "labels": {"instance": "%s"}}\n]\n' "${SEARCH_ENGINE}"
  fi
}

SEARCH_LOG=.lab/logs/search.log

# Points Mattermost at the engine lab.env names, or turns search off, when that
# differs from what it was last set up with. Otherwise it leaves Mattermost's
# search settings to the System Console, so changes made for a repro stick.
setup_search() {
  local wanted backend setting
  wanted="$(wanted_search)"
  if [[ "$(recorded_search)" == "${wanted}" ]]; then
    if [[ -n "${wanted}" ]]; then echo "    ${wanted} already set up"; else echo "    search off"; fi
    return 0
  fi
  : > "${LAB_DIR}/${SEARCH_LOG}"
  if [[ -z "${SEARCH_ENGINE}" ]]; then
    for setting in EnableAutocomplete EnableSearching EnableIndexing; do
      search_config_set "ElasticsearchSettings.${setting}" false
    done
    rm -f "$(search_record)"
    echo "    search turned off"
    return 0
  fi
  wait_for_search_engine
  backend="$(search_mmctl config get ElasticsearchSettings.Backend)"
  # Mattermost connects again when indexing comes back on, to the new engine.
  search_config_set ElasticsearchSettings.EnableIndexing false
  for setting in \
    "Backend ${SEARCH_ENGINE}" \
    "ConnectionURL http://${SEARCH_ENGINE}:9200" \
    "Username " \
    "Password " \
    "Sniff false"; do
    search_config_set "ElasticsearchSettings.${setting%% *}" "${setting#* }"
  done
  # Mattermost picks its Elasticsearch or OpenSearch code only when it starts.
  [[ "${backend}" == "\"${SEARCH_ENGINE}\"" ]] || restart_nodes
  for setting in EnableIndexing EnableSearching EnableAutocomplete; do
    search_config_set "ElasticsearchSettings.${setting}" true
  done
  wait_for_search_templates
  queue_bulk_index
  echo "${wanted}" > "$(search_record)"
  echo "    Mattermost searches with ${wanted}; the bulk index is queued (System Console > Environment > Elasticsearch)"
}

search_mmctl() {
  in_first env MMCTL_LOCAL_SOCKET_PATH="${LOCAL_SOCKET}" "${MMCTL}" --local "$@" 2>> "${LAB_DIR}/${SEARCH_LOG}" \
    || die_with_log "${LAB_DIR}/${SEARCH_LOG}" "mmctl $1 $2 $3 failed (log: ${SEARCH_LOG})."
}

search_config_set() { search_mmctl config set "$1" "$2" >> "${LAB_DIR}/${SEARCH_LOG}"; }

in_search() { compose exec -T "${SEARCH_ENGINE}" "$@"; }

wait_for_search_engine() {
  local deadline=$(( $(date +%s) + 300 ))
  until in_search curl -fsS -o /dev/null 'http://localhost:9200/_cluster/health?wait_for_status=yellow&timeout=1s' 2>/dev/null; do
    (( $(date +%s) < deadline )) \
      || die "${SEARCH_ENGINE} didn't become healthy within 5 minutes. Look at its log: docker exec ${COMPOSE_PROJECT_NAME}-${SEARCH_ENGINE}-1 tail -n 50 logs/mattermost-lab.log"
    sleep 5
  done
}

# One node at a time, so the cluster stays up.
restart_nodes() {
  local i
  for (( i = 1; i <= NODE_COUNT; i++ )); do
    compose exec -T "$(node_name "${i}")" systemctl restart mattermost >> "${LAB_DIR}/${SEARCH_LOG}" 2>&1 \
      || die_with_log "${LAB_DIR}/${SEARCH_LOG}" "Restarting Mattermost on $(node_name "${i}") failed (log: ${SEARCH_LOG})."
    wait_for_node "${i}"
  done
  echo "    restarted Mattermost for the new engine"
}

# Mattermost creates its index templates once it has connected to the engine.
wait_for_search_templates() {
  local deadline=$(( $(date +%s) + 300 ))
  until in_search curl -fsS -o /dev/null 'http://localhost:9200/_index_template/*posts*' 2>/dev/null; do
    (( $(date +%s) < deadline )) \
      || die "Mattermost didn't connect to ${SEARCH_ENGINE} within 5 minutes. Look at the Elasticsearch page in the System Console, and Mattermost's log: docker exec ${COMPOSE_PROJECT_NAME}-$(node_name 1)-1 journalctl -u mattermost"
    sleep 5
  done
}

queue_bulk_index() {
  local out
  out="$(in_first curl -sS --max-time 10 --unix-socket "${LOCAL_SOCKET}" -X POST \
    -d '{"type":"elasticsearch_post_indexing"}' http://localhost/api/v4/jobs 2>&1)" || true
  echo "${out}" >> "${LAB_DIR}/${SEARCH_LOG}"
  [[ "${out}" == *'"type":"elasticsearch_post_indexing"'* ]] \
    || die_with_log "${LAB_DIR}/${SEARCH_LOG}" "Queuing the bulk index failed (log: ${SEARCH_LOG})."
}
