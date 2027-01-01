# Use a fixed build epoch across local builds and CI.
ARG SOURCE_DATE_EPOCH=0
ARG VARIANT=lean
ARG NODE_TAG=26-trixie-slim
ARG GO_TAG=1.27-trixie
ARG PYTHON_TAG=3-slim-trixie

FROM node:${NODE_TAG} AS node
FROM ghcr.io/astral-sh/uv:0.14.0 AS uv
FROM ghcr.io/jdx/mise:2026.12.22 AS mise
FROM docker:29-cli AS docker-cli
FROM golang:${GO_TAG} AS go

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
RUN --mount=type=secret,id=github_token set -eu; \
    case "$TARGETARCH" in \
        amd64) target=x86_64-unknown-linux-musl ;; \
        arm64) target=aarch64-unknown-linux-musl ;; \
        *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    archive="codex-package-${target}.tar.gz"; \
    if [ -s /run/secrets/github_token ]; then \
        (umask 077; printf 'header = "Authorization: Bearer %s"\n' "$(tr -d '\r\n' < /run/secrets/github_token)" > /tmp/curl-auth.cfg); \
        curl -fsSL --retry 3 -K /tmp/curl-auth.cfg "https://api.github.com/repos/openai/codex/releases/tags/rust-v${CODEX_VERSION}" -o /tmp/release.json; \
        rm -f /tmp/curl-auth.cfg; \
    else \
        curl -fsSL --retry 3 "https://api.github.com/repos/openai/codex/releases/tags/rust-v${CODEX_VERSION}" -o /tmp/release.json; \
    fi; \
    digest="$(jq -er --arg name "$archive" '.assets[] | select(.name == $name) | .digest | ltrimstr("sha256:")' /tmp/release.json)"; \
    curl -fsSL --retry 3 "https://github.com/openai/codex/releases/download/rust-v${CODEX_VERSION}/$archive" -o /tmp/codex.tar.gz; \
    printf '%s  /tmp/codex.tar.gz\n' "$digest" > /tmp/codex.sha256; \
    sha256sum --strict -c /tmp/codex.sha256; \
    mkdir -p /opt/codex; \
    tar -xzf /tmp/codex.tar.gz -C /opt/codex; \
    rm -rf /tmp/codex.tar.gz /tmp/codex.sha256 /tmp/release.json /opt/codex/codex-resources/voice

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

FROM --platform=$BUILDPLATFORM node:${NODE_TAG} AS rea-cli-base
# renovate: datasource=npm depName=rea-agents
ARG REA_VERSION=7.2.0
RUN set -eu; \
    npm install --prefix /opt/rea --ignore-scripts --omit=optional --no-audit --no-fund --no-package-lock "rea-agents@$REA_VERSION"; \
    npm cache clean --force; \
    rm -rf /opt/rea/node_modules/rea-agents/native/windows; \
    find /opt/rea/node_modules -type f \( -name '*.map' -o -name '*.pdb' \) -delete; \
    find /opt/rea/node_modules -type d \( -name '*-win32-*' -o -name '*-darwin-*' -o -name '*-musl' \) -prune -exec rm -rf {} +

# Give each download stage only its own release metadata.
RUN --network=none node --input-type=module -e '\
    import { writeFileSync } from "node:fs"; \
    import { SUPPORTED_GHIDRA_VERSION } from "/opt/rea/node_modules/rea-agents/dist/ghidra/GhidraReleasePolicy.js"; \
    import { JADX_RELEASE } from "/opt/rea/node_modules/rea-agents/dist/android/JadxRelease.js"; \
    writeFileSync("/tmp/ghidra-version", SUPPORTED_GHIDRA_VERSION); \
    writeFileSync("/tmp/jadx.json", JSON.stringify(JADX_RELEASE))'

FROM rea-cli-base AS rea-cli
ARG TARGETARCH
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) other_arch=arm64 ;; \
        arm64) other_arch=x64 ;; \
        *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    find /opt/rea/node_modules -type d \( \
        -name "*-linux-${other_arch}" -o -name "*-linux-${other_arch}-*" \
    \) -prune -exec rm -rf {} +

FROM download AS ghidra
COPY --from=rea-cli-base /tmp/ghidra-version /tmp/ghidra-version
# The release archive includes a build date. Get its URL and digest from the same release.
# hadolint ignore=DL3008
RUN --mount=type=secret,id=github_token set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends unzip; \
    rm -rf /var/lib/apt/lists/*; \
    GHIDRA_VERSION="$(cat /tmp/ghidra-version)"; \
    if [ -s /run/secrets/github_token ]; then \
        (umask 077; printf 'header = "Authorization: Bearer %s"\n' "$(tr -d '\r\n' < /run/secrets/github_token)" > /tmp/curl-auth.cfg); \
        curl -fsSL --retry 3 -K /tmp/curl-auth.cfg "https://api.github.com/repos/NationalSecurityAgency/ghidra/releases/tags/Ghidra_${GHIDRA_VERSION}_build" -o /tmp/release.json; \
        rm -f /tmp/curl-auth.cfg; \
    else \
        curl -fsSL --retry 3 "https://api.github.com/repos/NationalSecurityAgency/ghidra/releases/tags/Ghidra_${GHIDRA_VERSION}_build" -o /tmp/release.json; \
    fi; \
    url="$(jq -er '.assets[] | select(.name | endswith(".zip")) | .browser_download_url' /tmp/release.json)"; \
    digest="$(jq -er '.assets[] | select(.name | endswith(".zip")) | .digest | ltrimstr("sha256:")' /tmp/release.json)"; \
    curl -fsSL --retry 3 "$url" -o /tmp/ghidra.zip; \
    printf '%s  /tmp/ghidra.zip\n' "$digest" > /tmp/ghidra.sha256; \
    sha256sum -c /tmp/ghidra.sha256; \
    unzip -q /tmp/ghidra.zip -d /opt; \
    mv "/opt/ghidra_${GHIDRA_VERSION}_PUBLIC" /opt/ghidra; \
    rm /tmp/ghidra.zip /tmp/ghidra.sha256 /tmp/release.json; \
    # Prune docs, uninstalled extensions, live-debugger/server/BSim/PyGhidra modules, Windows data/FunctionID DBs, source archives and non-Linux binaries.
    rm -rf \
        /opt/ghidra/docs \
        /opt/ghidra/Extensions \
        /opt/ghidra/server \
        /opt/ghidra/Ghidra/Debug \
        /opt/ghidra/Ghidra/Features/BSim \
        /opt/ghidra/Ghidra/Features/BSimFeatureVisualizer \
        /opt/ghidra/Ghidra/Features/GhidraServer \
        /opt/ghidra/Ghidra/Features/PyGhidra \
        /opt/ghidra/Ghidra/Features/VersionTrackingBSim \
        /opt/ghidra/Ghidra/Features/Base/data/symbols/win16 \
        /opt/ghidra/Ghidra/Features/Base/data/symbols/win32 \
        /opt/ghidra/Ghidra/Features/Base/data/symbols/win64 \
        /opt/ghidra/Ghidra/Features/Base/data/typeinfo/win32 \
        /opt/ghidra/Ghidra/Features/FunctionID/data/vs*.fidbf; \
    find /opt/ghidra -type f -name '*-src.zip' -delete; \
    find /opt/ghidra -type d \( -name 'win_*' -o -name 'mac_*' \) -prune -exec rm -rf {} +

FROM ghidra AS ghidra-runtime
RUN rm -rf /opt/ghidra/Ghidra/Features/Decompiler/src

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

FROM python:${PYTHON_TAG} AS lean

# Package versions intentionally track Debian updates.
# Install logs, including update-alternatives, contain wall-clock times even with SOURCE_DATE_EPOCH.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl dropbear-bin git jq just openssh-client time unzip \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log /var/log/alternatives.log /var/cache/ldconfig/aux-cache

COPY --link --from=uv /uv /uvx /usr/local/bin/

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

FROM lean AS full-packages
# Node needs libstdc++ and, on arm64, libatomic.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential fontconfig libatomic1 libcairo2 libffi-dev libssl-dev libstdc++6 pkg-config procps zlib1g-dev zsh \
    && rm -f /usr/bin/lto-dump* /usr/bin/*-linux-gnu-lto-dump* \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log /var/log/alternatives.log /var/cache/ldconfig/aux-cache

# The targets arrive in linked layers after each variant has installed its packages.
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
    && ln -s /usr/local/go/bin/go /usr/local/bin/go \
    && ln -s /usr/local/go/bin/gofmt /usr/local/bin/gofmt

FROM full-packages AS stripped-tools
# Use the target's binutils from build-essential. Keep the unstripped files out of image layers.
RUN --network=none --mount=type=tmpfs,target=/root \
    --mount=from=node,source=/usr/local/bin,target=/mnt/node \
    --mount=from=mise,source=/usr/local/bin,target=/mnt/mise \
    strip -o /usr/local/bin/node /mnt/node/node \
    && strip -o /usr/local/bin/mise /mnt/mise/mise \
    && node --version \
    && mise --version

# Keep these copies in sync with rea. Separate layers let each tool update independently.
FROM full-packages AS full
COPY --link --from=go /usr/local/go /usr/local/go
COPY --link --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --link --from=docker-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
COPY --link --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
COPY --link --from=stripped-tools /usr/local/bin/node /usr/local/bin/node
COPY --link --from=stripped-tools /usr/local/bin/mise /usr/local/bin/mise

FROM download AS jadx
WORKDIR /opt/rea
COPY --from=rea-cli-base /tmp/jadx.json /tmp/jadx.json
RUN set -eu; \
    url="$(jq -er .url /tmp/jadx.json)"; \
    revision="$(jq -er .revision /tmp/jadx.json)"; \
    sha256="$(jq -er .sha256 /tmp/jadx.json)"; \
    curl -fsSL --retry 3 "$url" -o jadx-headless-mcp.jar; \
    curl -fsSL --retry 3 "https://raw.githubusercontent.com/1013503897/jadx-headless-mcp/$revision/LICENSE" -o LICENSE.jadx-headless-mcp; \
    printf '%s  jadx-headless-mcp.jar\n' "$sha256" > jar.sha256; \
    echo '612097054771e7268f449b9d479bd47e7ef0901961d1515804e03f1d84e1920d  LICENSE.jadx-headless-mcp' > license.sha256; \
    sha256sum --strict -c jar.sha256 license.sha256

# Debian ships static emulators together. Keep only the ARM Linux emulator,
# and drop the rest here so BuildKit max-mode caches do not retain unused emulators.
FROM debian:13-slim AS qemu-arm
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends qemu-user \
    && find /usr/bin -maxdepth 1 -name 'qemu-*' ! -name 'qemu-arm' -delete \
    && rm -rf /var/lib/apt/lists/*

# Install REA packages before adding tools so version bumps reuse the APT layer.
FROM full-packages AS rea
ARG JDK_VERSION=25
# Omit cross-GCC LTO and sanitizer runtimes; normal ARM C builds do not use them.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        7zip binutils-arm-none-eabi binutils-riscv64-linux-gnu binwalk bsdextrautils \
        esptool file gcc-arm-linux-gnueabihf hexedit hexyl libc6-dev-armhf-cross \
        "openjdk-${JDK_VERSION}-jdk-headless" vbindiff xxd \
    && rm -rf /usr/lib/jvm/java-"${JDK_VERSION}"-openjdk-*/jmods /var/lib/apt/lists/* \
    && rm -f \
        /usr/bin/arm-linux-gnueabihf-lto-dump* \
        /usr/libexec/gcc-cross/arm-linux-gnueabihf/*/lto1 \
        /usr/arm-linux-gnueabihf/lib/libasan.so* \
        /usr/arm-linux-gnueabihf/lib/libubsan.so* \
        /usr/lib/gcc-cross/arm-linux-gnueabihf/*/libasan* \
        /usr/lib/gcc-cross/arm-linux-gnueabihf/*/libubsan* \
        /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log /var/log/alternatives.log /var/cache/ldconfig/aux-cache
# Keep analysis libraries separate from project and system Python packages,
# and install them before linked tool copies so Ghidra/JADX/QEMU updates reuse this layer.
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
# renovate: datasource=pypi depName=unicorn
ARG UNICORN_VERSION=2.1.4
# Python loads the shared library and needs no static archive.
RUN uv venv --no-cache --python /usr/local/bin/python /opt/rea-python \
    && uv pip install --no-cache --python /opt/rea-python/bin/python \
        "pyelftools==$PYELFTOOLS_VERSION" "construct==$CONSTRUCT_VERSION" "kaitaistruct==$KAITAI_VERSION" \
        "capstone==$CAPSTONE_VERSION" "scapy==$SCAPY_VERSION" "bleak==$BLEAK_VERSION" "unicorn==$UNICORN_VERSION" \
    && rm /opt/rea-python/lib/python*/site-packages/unicorn/lib/libunicorn.a \
    && strip --strip-unneeded /opt/rea-python/lib/python*/site-packages/unicorn/lib/libunicorn.so.* \
    && printf '%s\n' '#!/bin/sh' 'exec /opt/rea-python/bin/python "$@"' > /usr/local/bin/rea-python \
    && chmod +x /usr/local/bin/rea-python
COPY --link --from=qemu-arm /usr/bin/qemu-arm /usr/local/bin/qemu-arm
COPY --link --from=ghidra-runtime /opt/ghidra /opt/ghidra
COPY --link --from=decompiler /out/ /opt/ghidra/Ghidra/Features/Decompiler/os/
COPY --link --from=jadx /opt/rea/jadx-headless-mcp.jar /opt/rea/LICENSE.jadx-headless-mcp /opt/rea/
COPY --link --from=rea-cli /opt/rea /opt/rea

ENV GHIDRA_INSTALL_DIR=/opt/ghidra \
    QEMU_LD_PREFIX=/usr/arm-linux-gnueabihf \
    REA_JADX_MCP_JAR=/opt/rea/jadx-headless-mcp.jar
# Herdr's implicit startup reads a login profile after OpenShell clears image ENV.
# Leave the parameter expansions for login time. Only embed these fixed paths.
# hadolint ignore=SC2016
RUN set -eu; \
    for name in GHIDRA_INSTALL_DIR QEMU_LD_PREFIX REA_JADX_MCP_JAR; do \
        value="$(printenv "$name")"; \
        printf 'export %s="${%s:-%s}"\n' "$name" "$name" "$value"; \
    done > /etc/profile.d/rea.sh
RUN ln -s /opt/rea/node_modules/.bin/rea /usr/local/bin/rea \
    && ln -s /opt/ghidra/support/analyzeHeadless /usr/local/bin/analyzeHeadless
# Keep the bundled skill and MCP server available with a new or mounted home.
RUN mkdir -p /etc/codex/skills \
    && ln -s /opt/rea/node_modules/rea-agents/skills/reverse-engineer-anything /etc/codex/skills/ \
    && printf '%s\n' \
        '[mcp_servers.rea]' \
        'command = "/usr/local/bin/rea"' \
        'args = ["mcp"]' \
        'startup_timeout_sec = 30' \
        'tool_timeout_sec = 420' \
        'env_vars = ["GHIDRA_INSTALL_DIR", "REA_JADX_MCP_JAR"]' \
        > /etc/codex/config.toml

# Match the tool copies in full after installing the REA dependencies.
COPY --link --from=go /usr/local/go /usr/local/go
COPY --link --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --link --from=docker-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
COPY --link --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
COPY --link --from=stripped-tools /usr/local/bin/node /usr/local/bin/node
COPY --link --from=stripped-tools /usr/local/bin/mise /usr/local/bin/mise

FROM download AS engineering
# renovate: branch=main
ADD https://github.com/zewelor/agents-skills.git#10315329c9d266175df2c2d6b788063399de8072 /tmp/skills
WORKDIR /opt/marketplace
RUN --network=none set -eu; \
    catalog=.agents/plugins/marketplace.json; \
    mkdir -p .agents/plugins plugins; \
    cp -R /tmp/skills/plugins/engineering plugins/; \
    jq '.plugins |= map(select(.name == "engineering"))' "/tmp/skills/$catalog" > "$catalog"

FROM ${VARIANT} AS runtime
# Keep frequent CLI releases after the expensive layers of every variant.
COPY --link --from=github-cli /usr/local/bin/gh /usr/local/bin/gh
COPY --link --from=herdr-download /usr/local/bin/herdr-core /usr/local/bin/herdr-core
COPY --link --from=codex-download /opt/codex /opt/codex
COPY --link --from=engineering /opt/marketplace /opt/marketplace
COPY hbox-agents.md /opt/hbox/AGENTS.md
COPY --chmod=755 codex-setup.sh /usr/local/bin/codex-setup
COPY --chmod=755 dropbear-entrypoint.sh /usr/local/bin/dropbear-entrypoint
COPY --chmod=755 entrypoint.sh /usr/local/bin/codex-entrypoint

ENV HOME=/home/codex \
    SHELL=/bin/bash

USER 1000:1000
WORKDIR /home/codex
EXPOSE 2222

CMD ["/usr/local/bin/codex-entrypoint"]
