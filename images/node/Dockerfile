# An app node: an amd64 AlmaLinux 9 machine running systemd, ready for the
# Parthenon installer. Parthenon accepts only RHEL-family 9 or 10; EL10 needs
# x86-64-v3, which is riskier under emulation, so this stays on 9.
# Do not float to a newer base without re-checking that systemd boots under
# Rosetta and QEMU: systemd 258+ reportedly fails as PID 1 under Rosetta.
FROM --platform=linux/amd64 docker.io/almalinux/9-init:9.9@sha256:6de7473609dba81c4d4dd93e47deebb7fbb0fa2c5bc79f965b024b67ad8ec5b9

# Parthenon's install.sh prerequisites plus its common role packages, so a
# fresh install doesn't spend minutes in dnf under emulation.
RUN dnf -y install \
      ansible-core python3 python3-libselinux gnupg2 tar openssl \
      policycoreutils-python-utils firewalld iproute \
      chrony gzip unzip acl procps-ng \
 && dnf clean all

# chronyd's default "-F 2" loads a seccomp filter, which fails to load in some
# container runtimes (seen on OrbStack, emulated amd64 and native arm64 alike),
# and Parthenon needs chronyd running.
RUN sed -i 's/^OPTIONS=.*/OPTIONS=""/' /etc/sysconfig/chronyd

# Parthenon needs the firewalld package but leaves the firewall alone when told
# to (firewall_manage: false). Running, its default zone would block the nodes'
# ports from the rest of the lab network, so it never starts.
RUN systemctl mask firewalld

# The one collection Parthenon needs, copied into its collections/ directory at
# install time so install.sh doesn't reach out to Ansible Galaxy.
RUN ansible-galaxy collection install 'ansible.posix:1.6.2' -p /opt/mattermost-lab/collections

# A fixed UID/GID so every node owns files in the shared data directory the
# same way. Parthenon's user task keeps an existing user's UID.
RUN groupadd --system --gid 2000 mattermost \
 && useradd --system --uid 2000 --gid 2000 --shell /sbin/nologin \
      --home-dir /opt/mattermost --no-create-home mattermost \
 && mkdir -p /var/opt/mattermost/data /var/lib/mattermost-lab
