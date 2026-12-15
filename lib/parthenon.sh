# shellcheck shell=bash

parthenon_dir() {
  if [[ -n "${PARTHENON_DIR}" ]]; then
    echo "${PARTHENON_DIR}"
  else
    echo "${LAB_DIR}/.cache/parthenon/${PARTHENON_REF}"
  fi
}

fetch_parthenon() {
  [[ -n "${PARTHENON_DIR}" ]] && { say "Using Parthenon from ${PARTHENON_DIR}"; return 0; }
  local dest tmp
  dest="$(parthenon_dir)"
  [[ -f "${dest}/install.sh" ]] && return 0
  say "Downloading Parthenon ${PARTHENON_REPO}@${PARTHENON_REF}"
  mkdir -p "${LAB_DIR}/.cache/parthenon"
  tmp="${dest}.download"
  rm -rf "${tmp}"
  mkdir -p "${tmp}"
  docker run --rm --platform linux/amd64 -v "${tmp}:/out" "$(node_base_image)" sh -c \
    "curl -fsSL 'https://codeload.github.com/${PARTHENON_REPO}/tar.gz/${PARTHENON_REF}' | tar -xz -C /out --strip-components=1" \
    || die "Downloading Parthenon ${PARTHENON_REPO}@${PARTHENON_REF} failed."
  [[ -f "${tmp}/install.sh" ]] || die "The Parthenon download has no install.sh. Check PARTHENON_REPO and PARTHENON_REF."
  mv "${tmp}" "${dest}"
}

copy_parthenon_to() {
  local node="$1"
  compose exec -T "${node}" rm -rf /opt/parthenon || return 1
  compose exec -T "${node}" mkdir -p /opt/parthenon || return 1
  tar -C "$(parthenon_dir)" --exclude ./.git --exclude ./.venv --exclude ./collections \
      --exclude './tests/*/out' -cf - . \
    | compose exec -T "${node}" tar -xf - -C /opt/parthenon --no-same-owner || return 1
  compose exec -T "${node}" cp -r /opt/mattermost-lab/collections /opt/parthenon/collections
}
