# syntax=docker/dockerfile:1.7.0

# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2025 Schubert Anselme <schubert@anselm.es>

ARG BASE_IMAGE=ubuntu:24.04
# checkov:skip=CKV_DOCKER_7
FROM ${BASE_IMAGE}

# MARK: - Packages

ENV DEBIAN_FRONTEND=noninteractive

# checkov:skip=CKV2_DOCKER_1
RUN <<EOF
#!/bin/bash
set -euo pipefail

# Force IPv4 for APT to avoid issues with IPv6-only networks
# echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4

# Workaround for APT repository issues in some environments
# apt-get update -yq -o Acquire::AllowInsecureRepositories=true
# apt-get install -y --no-install-recommends --allow-unauthenticated gpgv gnupg

apt-get update -yq
apt-get install -y --no-install-recommends \
  apt-transport-https \
  ca-certificates \
  curl \
  gnupg

curl -sSL https://pkgs.netbird.io/debian/public.key | gpg --dearmor --output /usr/share/keyrings/netbird-archive-keyring.gpg
echo 'deb [signed-by=/usr/share/keyrings/netbird-archive-keyring.gpg] https://pkgs.netbird.io/debian stable main' >/etc/apt/sources.list.d/netbird.list

# FIXME: install ip, dig, ping
apt-get update -yq
apt-get install -y --no-install-recommends \
  apparmor \
  bind9-dnsutils \
  cron \
  dbus \
  git \
  gnupg-agent \
  iproute2 \
  iptables \
  iputils-ping \
  iputils-tracepath \
  libseccomp2 \
  netbird \
  openssl \
  parted \
  python3 \
  software-properties-common \
  ssh \
  sudo \
  systemd \
  systemd-resolved \
  systemd-sysv \
  udev \
  unzip \
  util-linux \
  vim \
  wget \
  zsh
EOF

# MARK: - Content

COPY config/journal-to-tty.service /lib/systemd/system/journal-to-tty.service

# MARK: - Configuration

RUN <<EOF
#!/bin/bash
echo EDITOR='"vim"' >>/etc/environment
echo PAGER="cat" >>/etc/environment

echo export GPG_TTY='"$(tty)"' >/etc/profile.d/gpg.sh

echo >> /etc/skel/.profile
echo source /etc/profile >> /etc/skel/.profile

cp -f /etc/skel/.profile /etc/skel/.zprofile

# Environment Configuration
systemctl enable journal-to-tty.service
systemctl set-default multi-user.target

# Machine Boot Configuration
# Reset machine-id so each `container machine create` from this image gets a
# fresh one on first boot rather than sharing a baked-in value across instances.
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
ln -sf /etc/machine-id /var/lib/dbus/machine-id

# User Configuration
cp -f /etc/skel/.profile /home/ubuntu/.profile
chsh -s "$(command -v zsh)" "ubuntu"
echo "ubuntu ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/ubuntu
chmod 0440 /etc/sudoers.d/ubuntu
groups=(docker libvirt plugdev sudo)
for g in "${groups[@]}"; do
  usermod -aG "${g}" "ubuntu"
done

# Clean Up
rm -rf /var/lib/apt/lists/*
EOF

# MARK: - User

USER ubuntu

RUN <<EOF
#!/bin/bash
cp -f /etc/skel/.profile /home/ubuntu/.profile
cp -f /etc/skel/.zprofile /home/ubuntu/.zprofile
curl -fsSLo /tmp/ohmyzsh-install.sh https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh
bash /tmp/ohmyzsh-install.sh --unattended
rm -f /tmp/ohmyzsh-install.sh
EOF

# MARK: - Runtime

HEALTHCHECK NONE

WORKDIR /home/ubuntu
CMD ["/bin/zsh", "-l"]
