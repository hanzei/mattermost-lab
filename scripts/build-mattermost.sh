#!/usr/bin/env bash
# Builds Mattermost Enterprise for the lab's amd64 nodes from a local checkout,
# laid out like a release, for MATTERMOST_TARBALL.
#
#   scripts/build-mattermost.sh [path to the mattermost repo]
#
# The repo defaults to MATTERMOST_SRC, else ~/src/mattermost/mattermost. The
# enterprise repo must sit next to it, or set BUILD_ENTERPRISE_DIR: without it
# make quietly builds Team Edition, which can't cluster. Whatever each repo has
# checked out is what gets built. Without gpg, the prepackaged plugins are left
# out (the lab doesn't need them); set PLUGIN_PACKAGES to choose them yourself.
set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$(cd "${1:-${MATTERMOST_SRC:-${HOME}/src/mattermost/mattermost}}" && pwd)"
ENTERPRISE="${BUILD_ENTERPRISE_DIR:-$(dirname "${SRC}")/enterprise}"
DEST="${LAB_DIR}/.cache/builds/mattermost-enterprise-linux-amd64.tar.gz"
BUILT="${SRC}/server/dist/mattermost-enterprise-linux-amd64.tar.gz"

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[[ -f "${SRC}/server/Makefile" ]] || die "${SRC} isn't a mattermost repo checkout (no server/Makefile)."
[[ -d "${ENTERPRISE}" ]] || die "No enterprise repo at ${ENTERPRISE}. Clone it there or set BUILD_ENTERPRISE_DIR."

for repo in "${SRC}" "${ENTERPRISE}"; do
  printf '==> %s: %s %s\n' "$(basename "${repo}")" "$(git -C "${repo}" branch --show-current)" "$(git -C "${repo}" log -1 --format='%h %s')"
done

make_args=(BUILD_ENTERPRISE_DIR="${ENTERPRISE}")
if [[ -z "${PLUGIN_PACKAGES+set}" ]] && ! command -v gpg >/dev/null; then
  echo "==> gpg isn't installed, so the build leaves out the prepackaged plugins"
  make_args+=(PLUGIN_PACKAGES=)
fi

rm -f "${BUILT}"
# A cross build has no Linux C toolchain, and some Go installs (Nix's) turn cgo on.
# The Makefile uses $(PWD), so run it from server/ rather than with make -C.
(cd "${SRC}/server" && CGO_ENABLED=0 make "${make_args[@]}" build-linux-amd64 build-client package-linux-amd64)
[[ -f "${BUILT}" ]] || die "make finished, but left no ${BUILT}. Check the enterprise repo was found."

# Built on a Mac, bsdtar keeps everything but the binaries under ../mattermost/,
# which GNU tar in the nodes won't unpack. Repack it under mattermost/.
mkdir -p "$(dirname "${DEST}")"
work="$(mktemp -d "${TMPDIR:-/tmp}/build-mattermost.XXXXXX")"
trap 'rm -rf "${work}"' EXIT
if tar --version | grep -q bsdtar; then
  tar -xzf "${BUILT}" -C "${work}" -s ',^\.\./,,'
else
  tar -xzf "${BUILT}" -C "${work}" --transform 's,^\.\./,,'
fi
[[ -x "${work}/mattermost/bin/mattermost" && -f "${work}/mattermost/config/config.json" ]] \
  || die "${BUILT} doesn't hold mattermost/bin/mattermost and mattermost/config/config.json."
COPYFILE_DISABLE=1 tar --no-xattrs -C "${work}" -czf "${DEST}.tmp" mattermost
mv "${DEST}.tmp" "${DEST}"

echo "==> Built ${DEST}"
echo "    Set MATTERMOST_TARBALL=.cache/builds/$(basename "${DEST}") in lab.env, then run ./lab start."
