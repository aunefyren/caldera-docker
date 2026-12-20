# syntax=docker/dockerfile:1

# --- fetch stage ------------------------------------------------------------
# Pinned to the *build* platform: the only arch-dependent thing here is which
# tarball we pull, so there is no reason to run curl/jq under QEMU emulation
# when building the arm images.
FROM --platform=$BUILDPLATFORM debian:trixie-slim AS fetch

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        jq \
    && rm -rf /var/lib/apt/lists/*

ARG TARGETARCH
ARG TARGETVARIANT

# Expected release. Empty (the default) pins the build to version.json, so a
# local build reproduces the version this commit claims. CI passes the version
# it just detected upstream -- a stable release or a beta such as
# 1.2.0-beta.38. Pass "latest" to deliberately accept whatever the stable lane
# is serving right now.
ARG CALDERA_VERSION=""

COPY version.json /tmp/version.json

# Upstream publishes every release under an immutable versioned path,
# v<version>/caldera-music-<version>-linux-<arch>.tar.gz, alongside rolling
# latest/ (stable) and beta/latest/ prefixes. A named version is fetched from
# its versioned path: the rolling prefixes can lag behind latest.json on the
# CDN, and per arch at that. Only CALDERA_VERSION=latest uses the rolling
# stable prefix. Either way there are no checksum files, so we still compare
# the VERSION inside the tarball against what was asked for and fail the build
# on a mismatch. The image is then either exactly the advertised version or it
# does not build; it never drifts silently.
RUN set -eu; \
    case "${TARGETARCH}${TARGETVARIANT:-}" in \
        amd64*) arch=x86_64  ;; \
        arm64*) arch=aarch64 ;; \
        armv7*) arch=armv7   ;; \
        *) echo "unsupported platform: ${TARGETARCH}${TARGETVARIANT:-}" >&2; \
           echo "supported: linux/amd64, linux/arm64, linux/arm/v7" >&2; \
           exit 1 ;; \
    esac; \
    expected="${CALDERA_VERSION:-$(jq -r '.version' /tmp/version.json)}"; \
    base="https://releases.caldera.homes/music/headless"; \
    if [ "$expected" = "latest" ]; then \
        url="$base/latest/caldera-music-linux-${arch}.tar.gz"; \
    else \
        url="$base/v${expected}/caldera-music-${expected}-linux-${arch}.tar.gz"; \
    fi; \
    mkdir -p /out; \
    curl -sSfL "$url" | tar xz -C /out; \
    actual="$(cat /out/VERSION)"; \
    if [ "$expected" != "latest" ] && [ "$expected" != "$actual" ]; then \
        echo "version mismatch: expected '$expected', tarball contains '$actual' ($url)" >&2; \
        exit 1; \
    fi; \
    echo "caldera-music $actual ($arch)"

# The daemon self-updates by exec'ing the bundled upgrade.sh, which would rewrite
# the install dir in the container's ephemeral layer -- changes that vanish on
# recreate and get re-downloaded on the next release. The image is the source of
# truth here, so drop the updater. The systemd unit and the $HOME-bound wrapper
# script are equally meaningless in a container.
RUN rm -f /out/upgrade.sh /out/caldera-music.service /out/caldera-music

# --- runtime stage ----------------------------------------------------------
FROM debian:trixie-slim

# libasound2 is the t64 package in trixie. FFmpeg ships inside the tarball, so
# ALSA plus the C++ runtime is the whole dependency list -- the binary needs at
# most GLIBC 2.30, well under trixie's.
#
# alsa-ucm-conf and alsa-topology-conf are only Recommends of libasound2-data,
# so --no-install-recommends drops them. Plenty of cards need their UCM profiles
# to enumerate at all, and the symptom is "No audio output devices found" rather
# than anything naming ALSA, so they are worth the ~200 kB.
#
# passwd (useradd/groupadd/usermod) and util-linux (setpriv) back the PUID/PGID
# privilege drop in the entrypoint. Both are priority:required in Debian and so
# are already in the base image; naming them makes the dependency explicit and
# survives a future slimming of that base.
RUN apt-get update && apt-get install -y --no-install-recommends \
        alsa-topology-conf \
        alsa-ucm-conf \
        ca-certificates \
        libasound2t64 \
        libstdc++6 \
        passwd \
        util-linux \
        zlib1g \
    && rm -rf /var/lib/apt/lists/*

COPY --from=fetch /out /opt/caldera-music

# --chmod is required, not cosmetic: this repo is normally checked out on a
# Windows/WSL mount where the executable bit does not survive, so entrypoint.sh
# is committed as 0644 and a plain COPY yields "permission denied" at startup.
# Setting the mode here makes the image independent of the source file's mode.
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

# XDG_CACHE_HOME keeps the audio cache inside the config volume. Left alone the
# daemon puts it in $HOME/.cache, which in a container means /root/.cache: lost
# on every recreate, and unwritable once PUID/PGID drop us to a user whose home
# does not exist. Pointing it at /config fixes persistence and permissions at
# once, since the entrypoint already owns that path.
ENV LD_LIBRARY_PATH=/opt/caldera-music/lib \
    CALDERA_CONFIG=/config \
    XDG_CACHE_HOME=/config/cache

VOLUME /config

# 32500/tcp Plex Companion control, 32412/udp GDM discovery (how Plex clients
# find this player), 9999/udp xita multi-room audio, 44201/udp Snapjack node
# discovery. The two discovery ports are multicast and do not usefully cross a
# bridge network -- see network_mode: host in the README.
EXPOSE 32500
EXPOSE 32412/udp
EXPOSE 9999/udp
EXPOSE 44201/udp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
