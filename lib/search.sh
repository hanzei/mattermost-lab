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
