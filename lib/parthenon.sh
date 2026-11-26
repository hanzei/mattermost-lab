# shellcheck shell=bash
# Where Parthenon comes from: a local checkout in PARTHENON_DIR, or the pinned
# PARTHENON_REF downloaded once into .cache/parthenon/<ref>/.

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
  # A throwaway container does the download, so the host needs no curl.
  docker run --rm --platform linux/amd64 -v "${tmp}:/out" "$(node_base_image)" sh -c \
    "curl -fsSL 'https://codeload.github.com/${PARTHENON_REPO}/tar.gz/${PARTHENON_REF}' | tar -xz -C /out --strip-components=1" \
    || die "Downloading Parthenon ${PARTHENON_REPO}@${PARTHENON_REF} failed."
  [[ -f "${tmp}/install.sh" ]] || die "The Parthenon download has no install.sh. Check PARTHENON_REPO and PARTHENON_REF."
  mv "${tmp}" "${dest}"
}

# Copies Parthenon into a node at /opt/parthenon, with the collection baked
# into the node image, leaving out anything a local checkout built for itself.
copy_parthenon_to() {
  local node="$1"
  compose exec -T "${node}" rm -rf /opt/parthenon || return 1
  compose exec -T "${node}" mkdir -p /opt/parthenon || return 1
  tar -C "$(parthenon_dir)" --exclude ./.git --exclude ./.venv --exclude ./collections \
      --exclude './tests/*/out' -cf - . \
    | compose exec -T "${node}" tar -xf - -C /opt/parthenon --no-same-owner || return 1
  compose exec -T "${node}" cp -r /opt/golden-path/collections /opt/parthenon/collections
}
