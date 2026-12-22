#!/usr/bin/env bash
# Builds Mattermost Enterprise for the lab's amd64 nodes, laid out like a
# release, into .cache/builds/ for MATTERMOST_TARBALL.
#
#   scripts/build-mattermost.sh            # what your checkouts have checked out
#   scripts/build-mattermost.sh --master   # origin/master, in worktrees under .cache/src/
#
# The mattermost repo is MATTERMOST_SRC, else ~/src/mattermost/mattermost, and
# the enterprise repo must sit next to it. --master fetches both and builds in
# the lab's own worktrees, so your checkouts are left as they are.
set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${MATTERMOST_SRC:-${HOME}/src/mattermost/mattermost}"
ENTERPRISE="$(dirname "${SRC}")/enterprise"
DEST="${LAB_DIR}/.cache/builds/mattermost-enterprise-linux-amd64.tar.gz"

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[[ -f "${SRC}/server/Makefile" ]] || die "${SRC} isn't a mattermost repo checkout. Set MATTERMOST_SRC."
# Without it, make quietly builds Team Edition, which can't cluster.
[[ -d "${ENTERPRISE}" ]] || die "No enterprise repo at ${ENTERPRISE}."

if [[ "${1:-}" == --master ]]; then
  for repo in "${SRC}" "${ENTERPRISE}"; do
    wt="${LAB_DIR}/.cache/src/$(basename "${repo}")"
    echo "==> Fetching $(basename "${repo}")"
    git -C "${repo}" fetch -q origin master
    if [[ -d "${wt}" ]]; then
      git -C "${wt}" checkout -q -f --detach origin/master
    else
      git -C "${repo}" worktree add -q --detach "${wt}" origin/master
    fi
  done
  SRC="${LAB_DIR}/.cache/src/mattermost"
  ENTERPRISE="${LAB_DIR}/.cache/src/enterprise"
fi

for repo in "${SRC}" "${ENTERPRISE}"; do
  echo "==> $(basename "${repo}"): $(git -C "${repo}" log -1 --format='%h %s')"
done

# npm refuses any Node but the one in .nvmrc, and a shell's cd hook doesn't
# switch versions inside a script, so ask fnm for it when it's there.
node=()
if command -v fnm >/dev/null; then
  node=(fnm exec --using "${SRC}/.nvmrc" --)
fi

BUILT="${SRC}/server/dist/mattermost-enterprise-linux-amd64.tar.gz"
rm -f "${BUILT}"
# Cross builds have no Linux C toolchain, so no cgo. The lab doesn't need the
# prepackaged plugins, which also need gpg. The Makefile uses $(PWD), so run it
# from server/ rather than with make -C.
(cd "${SRC}/server" && CGO_ENABLED=0 "${node[@]}" make BUILD_ENTERPRISE_DIR="${ENTERPRISE}" PLUGIN_PACKAGES= \
  build-linux-amd64 build-client package-linux-amd64)
[[ -f "${BUILT}" ]] || die "make finished, but left no ${BUILT}."

# Built on a Mac, bsdtar keeps everything but the binaries under ../mattermost/,
# which GNU tar in the nodes won't unpack. Repack it under mattermost/.
work="$(mktemp -d "${TMPDIR:-/tmp}/build-mattermost.XXXXXX")"
trap 'rm -rf "${work}"' EXIT
if tar --version | grep -q bsdtar; then
  tar -xzf "${BUILT}" -C "${work}" -s ',^\.\./,,'
else
  tar -xzf "${BUILT}" -C "${work}" --transform 's,^\.\./,,'
fi
[[ -x "${work}/mattermost/bin/mattermost" ]] || die "${BUILT} doesn't hold mattermost/bin/mattermost."
mkdir -p "$(dirname "${DEST}")"
COPYFILE_DISABLE=1 tar --no-xattrs -C "${work}" -czf "${DEST}.tmp" mattermost
mv "${DEST}.tmp" "${DEST}"

echo "==> Built ${DEST}"
