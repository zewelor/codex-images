# Use a fixed build epoch across local builds and CI.
ARG SOURCE_DATE_EPOCH=0
ARG VARIANT=lean

FROM node:26-trixie-slim AS node
FROM ghcr.io/astral-sh/uv:0.14.0 AS uv

FROM --platform=$BUILDPLATFORM debian:13-slim AS download

# Package versions intentionally track Debian updates.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl jq \
    && rm -rf /var/lib/apt/lists/*

FROM download AS codex-download
ARG TARGETARCH
# renovate: datasource=github-releases depName=openai/codex extractVersion=^rust-v(?<version>\d+\.\d+\.\d+)$
ARG CODEX_VERSION=0.180.0
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) target=x86_64-unknown-linux-musl ;; \
        arm64) target=aarch64-unknown-linux-musl ;; \
        *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl -fLsS --retry 3 \
        "https://github.com/openai/codex/releases/download/rust-v${CODEX_VERSION}/codex-package-${target}.tar.gz" \
        -o /tmp/codex.tar.gz; \
    mkdir -p /opt/codex; \
    tar -xzf /tmp/codex.tar.gz -C /opt/codex; \
    rm -rf /tmp/codex.tar.gz /opt/codex/codex-resources/voice

FROM download AS herdr-download
ARG TARGETARCH
# renovate: datasource=github-tags depName=herdrdev/herdr-core extractVersion=^v(?<version>\d+\.\d+\.\d+)$
ARG HERDR_CORE_VERSION=0.1.23
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) arch=x86_64 ;; \
        arm64) arch=aarch64 ;; \
        *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 -o /tmp/herdr-core.json \
        "https://releases.herdr.dev/core/${HERDR_CORE_VERSION}/manifest.json"; \
    url="$(jq -er --arg target "linux-${arch}" '.targets[$target].url' /tmp/herdr-core.json)"; \
    sha256="$(jq -er --arg target "linux-${arch}" '.targets[$target].sha256' /tmp/herdr-core.json)"; \
    curl -fsSL --retry 3 -o /tmp/herdr-core.tar.gz "$url"; \
    printf '%s  /tmp/herdr-core.tar.gz\n' "$sha256" > /tmp/herdr-core.sha256; \
    sha256sum -c /tmp/herdr-core.sha256; \
    tar -xzf /tmp/herdr-core.tar.gz -C /usr/local/bin herdr-core; \
    rm /tmp/herdr-core.*

FROM download AS ghidra
# renovate: datasource=github-releases depName=NationalSecurityAgency/ghidra versioning=loose extractVersion=^Ghidra_(?<version>\d+\.\d+(?:\.\d+)?)_build$
ARG GHIDRA_VERSION=12.2
# The release archive includes a build date. Get its URL and digest from the same release.
# hadolint ignore=DL3008
RUN set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends unzip; \
    rm -rf /var/lib/apt/lists/*; \
    curl -fsSL --retry 3 "https://api.github.com/repos/NationalSecurityAgency/ghidra/releases/tags/Ghidra_${GHIDRA_VERSION}_build" -o /tmp/release.json; \
    url="$(jq -er '.assets[] | select(.name | endswith(".zip")) | .browser_download_url' /tmp/release.json)"; \
    digest="$(jq -er '.assets[] | select(.name | endswith(".zip")) | .digest | ltrimstr("sha256:")' /tmp/release.json)"; \
    curl -fsSL --retry 3 "$url" -o /tmp/ghidra.zip; \
    printf '%s  /tmp/ghidra.zip\n' "$digest" > /tmp/ghidra.sha256; \
    sha256sum -c /tmp/ghidra.sha256; \
    unzip -q /tmp/ghidra.zip -d /opt; \
    mv "/opt/ghidra_${GHIDRA_VERSION}_PUBLIC" /opt/ghidra; \
    rm /tmp/ghidra.zip /tmp/ghidra.sha256 /tmp/release.json

# Ghidra ships the Linux x86-64 decompiler. Build the ARM64 binary from the same release.
FROM ghidra AS ghidra-arm64
ARG BUILDARCH
WORKDIR /opt/ghidra/Ghidra/Features/Decompiler/src/decompile/cpp
# hadolint ignore=DL3008
RUN set -eu; \
    apt-get update; \
    if [ "$BUILDARCH" = arm64 ]; then compiler=g++; else compiler=g++-aarch64-linux-gnu; fi; \
    apt-get install -y --no-install-recommends make "$compiler"; \
    rm -rf /var/lib/apt/lists/*; \
    make -j2 ghidra_opt CXX="aarch64-linux-gnu-g++ -std=c++11" ARCH_TYPE= MAKE_STATIC=-static; \
    install -D ghidra_opt /out/linux_arm_64/decompile

FROM ghidra AS ghidra-amd64
RUN mkdir /out

# TARGETARCH selects one of the two local Ghidra stages above.
# hadolint ignore=DL3006
FROM ghidra-${TARGETARCH} AS decompiler

FROM download AS github-cli
ARG TARGETARCH
WORKDIR /tmp
# renovate: datasource=github-releases depName=cli/cli
ARG GH_VERSION=2.108.0
RUN set -eu; \
    base="https://github.com/cli/cli/releases/download/v$GH_VERSION"; \
    archive="gh_${GH_VERSION}_linux_$TARGETARCH.tar.gz"; \
    curl -fsSL --retry 3 "$base/$archive" -o "$archive"; \
    curl -fsSL --retry 3 "$base/gh_${GH_VERSION}_checksums.txt" -o checksums.txt; \
    sha256sum --check --ignore-missing checksums.txt; \
    tar -xzf "$archive" --strip-components=2 -C /usr/local/bin "gh_${GH_VERSION}_linux_$TARGETARCH/bin/gh"; \
    rm "$archive" checksums.txt

FROM python:3-slim-trixie AS lean

# Package versions intentionally track Debian updates.
# Copied Node needs libstdc++ and, on arm64, libatomic.
# Drop install logs and the regenerable ldconfig aux-cache for stable rebuilds.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl dropbear-bin git jq just libatomic1 libstdc++6 openssh-client time unzip \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log /var/cache/ldconfig/aux-cache

COPY --from=uv /uv /uvx /usr/local/bin/
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

COPY --link --from=github-cli /usr/local/bin/gh /usr/local/bin/gh
COPY --link --from=codex-download /opt/codex /opt/codex
COPY --link --from=herdr-download /usr/local/bin/herdr-core /usr/local/bin/herdr-core

# Pass the build epoch through to useradd for a stable shadow entry.
ARG SOURCE_DATE_EPOCH
RUN useradd --create-home --uid 1000 --user-group --shell /bin/bash codex \
    && mkdir -p /home/codex/.ssh /home/codex/.codex /etc/dropbear \
    && chmod 700 /home/codex/.ssh /etc/dropbear \
    && chown -R codex:codex /home/codex /etc/dropbear \
    && ln -s /opt/codex/bin/codex /usr/local/bin/codex \
    && ln -s /opt/codex/bin/codex-code-mode-host /usr/local/bin/codex-code-mode-host \
    && ln -s /opt/codex/codex-path/rg /usr/local/bin/rg \
    && ln -s herdr-core /usr/local/bin/hc

FROM lean AS full
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential libffi-dev libssl-dev openjdk-25-jdk-headless pkg-config procps zlib1g-dev \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log /var/cache/ldconfig/aux-cache

COPY --from=golang:1.27-trixie /usr/local/go /usr/local/go
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
RUN ln -s /usr/local/go/bin/go /usr/local/bin/go \
    && ln -s /usr/local/go/bin/gofmt /usr/local/bin/gofmt

FROM download AS jadx
# renovate: datasource=github-releases depName=skylot/jadx
ARG JADX_VERSION=1.5.7
# hadolint ignore=DL3008
RUN set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends unzip; \
    rm -rf /var/lib/apt/lists/*; \
    curl -fsSL --retry 3 "https://api.github.com/repos/skylot/jadx/releases/tags/v$JADX_VERSION" -o /tmp/release.json; \
    archive="jadx-$JADX_VERSION.zip"; \
    digest="$(jq -er --arg name "$archive" '.assets[] | select(.name == $name) | .digest | ltrimstr("sha256:")' /tmp/release.json)"; \
    curl -fsSL --retry 3 "https://github.com/skylot/jadx/releases/download/v$JADX_VERSION/$archive" -o /tmp/jadx.zip; \
    printf '%s  /tmp/jadx.zip\n' "$digest" > /tmp/jadx.sha256; \
    sha256sum -c /tmp/jadx.sha256; \
    unzip -q /tmp/jadx.zip -d /opt/jadx; \
    chmod +x /opt/jadx/bin/jadx; \
    rm /tmp/jadx.zip /tmp/jadx.sha256 /tmp/release.json

FROM node AS rea-cli
# renovate: datasource=npm depName=rea-agents
ARG REA_VERSION=7.2.0
RUN npm install --prefix /opt/rea --ignore-scripts --no-audit --no-fund --no-package-lock "rea-agents@$REA_VERSION" \
    && npm cache clean --force

FROM full AS rea
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        7zip binutils-arm-none-eabi binutils-riscv64-linux-gnu binwalk bsdextrautils \
        esptool file hexedit hexyl vbindiff xxd \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log /var/cache/ldconfig/aux-cache
# Keep analysis libraries separate from project and system Python packages.
# renovate: datasource=pypi depName=pyelftools
ARG PYELFTOOLS_VERSION=0.33
# renovate: datasource=pypi depName=construct
ARG CONSTRUCT_VERSION=2.10.70
# renovate: datasource=pypi depName=kaitaistruct
ARG KAITAI_VERSION=0.11
# renovate: datasource=pypi depName=capstone
ARG CAPSTONE_VERSION=5.0.9
# renovate: datasource=pypi depName=scapy
ARG SCAPY_VERSION=2.8.0
# renovate: datasource=pypi depName=bleak
ARG BLEAK_VERSION=3.1.0
RUN uv venv --no-cache --python /usr/local/bin/python /opt/rea-python \
    && uv pip install --no-cache --python /opt/rea-python/bin/python \
        "pyelftools==$PYELFTOOLS_VERSION" "construct==$CONSTRUCT_VERSION" "kaitaistruct==$KAITAI_VERSION" \
        "capstone==$CAPSTONE_VERSION" "scapy==$SCAPY_VERSION" "bleak==$BLEAK_VERSION" \
    && printf '%s\n' '#!/bin/sh' 'exec /opt/rea-python/bin/python "$@"' > /usr/local/bin/rea-python \
    && chmod +x /usr/local/bin/rea-python
COPY --from=ghidra /opt/ghidra /opt/ghidra
COPY --from=decompiler /out/ /opt/ghidra/Ghidra/Features/Decompiler/os/
COPY --from=jadx /opt/jadx /opt/jadx
COPY --from=rea-cli /opt/rea /opt/rea
ENV GHIDRA_INSTALL_DIR=/opt/ghidra \
    GHIDRA_HEADLESS=/opt/ghidra/support/analyzeHeadless \
    REA_GHIDRA_STARTUP_TIMEOUT_MS=300000
# Herdr's implicit startup reads a login profile after OpenShell clears image ENV.
# Leave the parameter expansions for login time. Only embed these fixed paths and timeout.
# hadolint ignore=SC2016
RUN set -eu; \
    for name in GHIDRA_INSTALL_DIR GHIDRA_HEADLESS REA_GHIDRA_STARTUP_TIMEOUT_MS; do \
        value="$(printenv "$name")"; \
        printf 'export %s="${%s:-%s}"\n' "$name" "$name" "$value"; \
    done > /etc/profile.d/rea.sh
RUN ln -s /opt/rea/node_modules/.bin/rea /usr/local/bin/rea \
    && ln -s /opt/jadx/bin/jadx /usr/local/bin/jadx \
    && ln -s /opt/ghidra/support/analyzeHeadless /usr/local/bin/analyzeHeadless

FROM ${VARIANT} AS runtime
COPY --chmod=755 dropbear-entrypoint.sh /usr/local/bin/dropbear-entrypoint
COPY --chmod=755 entrypoint.sh /usr/local/bin/codex-entrypoint

ENV HOME=/home/codex \
    SHELL=/bin/bash

USER 1000:1000
WORKDIR /home/codex
EXPOSE 2222

CMD ["/usr/local/bin/codex-entrypoint"]
