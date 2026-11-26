# shellcheck shell=bash
# Checks that run before any container starts. The license check comes first
# and makes no Docker calls.

preflight() {
  check_license
  check_docker
  check_amd64
  check_ports
  check_subnet
  check_memory
  check_state
}

check_license() {
  local dir="${LAB_DIR}/license" files=() f
  for f in "${dir}"/*; do
    [[ -f "${f}" ]] && files+=("${f}")
  done
  if (( ${#files[@]} == 0 )); then
    die "No Mattermost license found. Put your Enterprise license file in ${dir}/ (cluster mode and metrics need one)."
  fi
  if (( ${#files[@]} > 1 )); then
    local list=""
    for f in "${files[@]}"; do list="${list}  ${f}\n"; done
    die "Found ${#files[@]} files in ${dir}/; keep exactly one license file there:\n${list}"
  fi
  # shellcheck disable=SC2034  # read when rendering the Parthenon answers
  LICENSE_FILE="$(basename "${files[0]}")"
}

check_docker() {
  docker info >/dev/null 2>&1 || die "Docker isn't reachable. Start Docker Desktop (or the Docker daemon) and try again."
  docker compose version >/dev/null 2>&1 || die "Docker Compose v2 ('docker compose') is missing. Update Docker."
}

check_amd64() {
  local arch
  arch="$(docker run --rm --platform linux/amd64 "$(node_base_image)" uname -m 2>/dev/null || true)"
  [[ "${arch}" == x86_64 ]] || die "Docker can't run amd64 containers here. On Docker Desktop for Mac, turn on \"Use Rosetta for x86_64/amd64 emulation on Apple Silicon\" under Settings > General, or switch the Virtual Machine Manager to QEMU."
}

node_base_image() { sed -n 's|^FROM --platform=linux/amd64 ||p' "${LAB_DIR}/images/node/Dockerfile"; }

check_ports() {
  local running name port service
  running=" $(compose ps --status running --services 2>/dev/null | tr '\n' ' ') "
  for name in MATTERMOST_PORT GRAFANA_PORT PROMETHEUS_PORT; do
    port="${!name}"
    case "${name}" in
      MATTERMOST_PORT) service=nginx ;; GRAFANA_PORT) service=grafana ;; PROMETHEUS_PORT) service=prometheus ;;
    esac
    # The lab's own running service holds its port; that's fine.
    [[ "${running}" == *" ${service} "* ]] && continue
    if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
      die "Port ${port} on 127.0.0.1 is already in use. Stop whatever uses it, or set ${name} in lab.env."
    fi
  done
}

check_subnet() {
  local name subnet
  # shellcheck disable=SC2016  # a Go template, not shell
  local format='{{$n := .Name}}{{range .IPAM.Config}}{{$n}} {{.Subnet}}{{"\n"}}{{end}}'
  while read -r name subnet; do
    [[ "${name}" == "${COMPOSE_PROJECT_NAME}_lab" ]] && continue
    if subnets_overlap "${LAB_SUBNET}" "${subnet}"; then
      die "LAB_SUBNET ${LAB_SUBNET} overlaps Docker network '${name}' (${subnet}). Pick another /24 in lab.env."
    fi
  done < <(docker network ls -q | xargs docker network inspect --format "${format}" 2>/dev/null)
}

# True when two IPv4 CIDRs share any address.
subnets_overlap() {
  local a b
  a="$(cidr_parts "$1")" || return 1
  b="$(cidr_parts "$2")" || return 1
  local a_ip="${a% *}" a_len="${a#* }" b_ip="${b% *}" b_len="${b#* }"
  local len=$(( a_len < b_len ? a_len : b_len ))
  local mask=$(( len == 0 ? 0 : (0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF ))
  (( (a_ip & mask) == (b_ip & mask) ))
}

# Prints "<address as integer> <prefix length>", or fails for anything not IPv4.
cidr_parts() {
  [[ "$1" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)/([0-9]+)$ ]] || return 1
  echo "$(( (BASH_REMATCH[1] << 24) + (BASH_REMATCH[2] << 16) + (BASH_REMATCH[3] << 8) + BASH_REMATCH[4] )) ${BASH_REMATCH[5]}"
}

check_memory() {
  local mem
  mem="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
  # Docker Desktop reports a little less than the VM size it was given.
  if is_int "${mem}" && (( mem < 7500 * 1024 * 1024 )); then
    warn "Docker has $(( mem / 1024 / 1024 )) MB of memory; the lab wants at least 8 GB. Raise it in Docker's settings if startup struggles."
  fi
  return 0
}
