ARG BASE_IMAGE=ubuntu:26.04
FROM ${BASE_IMAGE} AS repo-build

ENV DEBIAN_FRONTEND=noninteractive

ARG TARGET_PACKAGES="clevis clevis-luks clevis-systemd cryptsetup parted"

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        apt-rdepends \
        dpkg-dev \
        ca-certificates && \
    mkdir -p /offline-repo/debs && \
    cd /offline-repo/debs && \
    # collect list of all deps and download .deb files
    DEPS=$(apt-rdepends ${TARGET_PACKAGES} 2>/dev/null | grep -v "^ " | sort -u) && \
    for pkg in $DEPS; do \
        apt-get download "$pkg" 2>/dev/null || true; \
    done && \
    # generate index of local APT-repo
    cd /offline-repo && \
    dpkg-scanpackages debs /dev/null | gzip -9c > Packages.gz && \
    # generate install script for install packages local on remote server 
    cat << 'EOF' > /offline-repo/install.sh
#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIST_FILE="/etc/apt/sources.list.d/clevis-offline.list"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run this script as root (sudo ./install.sh)" >&2
    exit 1
fi

echo "deb [trusted=yes] file:${REPO_DIR} ./" > "$LIST_FILE"
trap 'rm -f "$LIST_FILE"' EXIT

apt-get update -o Dir::Etc::sourcelist="$LIST_FILE" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup="0"
EOF
    printf 'apt-get install -y --no-install-recommends %s\n' "${TARGET_PACKAGES}" >> /offline-repo/install.sh && \
    cat << 'EOF' >> /offline-repo/install.sh

echo "Offline installation completed successfully."
EOF
    chmod 755 /offline-repo/install.sh && \
    rm -rf /var/lib/apt/lists/*

# Entrypoint extract predefined repo to mounted volume /out
RUN cat << 'EOF' > /usr/local/bin/extract.sh
#!/bin/sh
set -eu
if [ ! -d "/out" ]; then
    echo "ERROR: Mount target directory to /out (e.g. -v ./clevis-debs:/out)" >&2
    exit 1
fi
cp -r /offline-repo/* /out/
echo "Extracted offline repository to /out"
EOF
RUN chmod 555 /usr/local/bin/extract.sh

# final image with packages and extractor script

FROM debian:trixie-slim

COPY --from=repo-build /usr/local/bin/extract.sh /usr/local/bin/extract.sh
COPY --from=repo-build /offline-repo /offline-repo

ENTRYPOINT ["/usr/local/bin/extract.sh"]
