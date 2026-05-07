# syntax=docker/dockerfile:1
#
# Image: Ubuntu 24.04 + C++ toolchain, sized to host the user's existing
# Claude Code installation via bind mounts.
#
# The `claude` binary itself is NOT installed into this image. At runtime we
# mount three host paths into the container:
#   1. ~/.claude                      -> user data (credentials, sessions),
#                                        mounted at the in-container $HOME
#   2. ~/.local/share/claude          -> the native binary tree, mounted at
#                                        the *host* path inside the container
#                                        because the `claude` symlink in
#                                        ~/.local/bin uses an absolute target
#                                        like /home/<host-user>/.local/share/
#                                        claude/versions/X.Y.Z and Linux
#                                        resolves the symlink against the
#                                        container's filesystem
#   3. ~/.local/bin (whole directory) -> contains the `claude` symlink; the
#                                        directory itself must exist because
#                                        Claude Code checks for it at startup
#
# This works because the Claude Code native installer ships a self-contained
# ELF binary (no Node.js needed). Glibc and CPU architecture must match
# between host and container -- Ubuntu 24.04 x86-64 on both is fine.
#
# The container runs as a non-root user whose UID/GID match the host so that
# any files written into bind-mounted directories appear with correct
# ownership on the host.

FROM ubuntu:24.04

# --- Build-time arguments -------------------------------------------------
# Aligns the in-container user with the host user via:
#   docker build --build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g) ...
ARG USER_UID=1000
ARG USER_GID=1000
ARG USERNAME=dev

# --- Environment ----------------------------------------------------------
# Stop apt from asking interactive questions (e.g. tzdata) during build.
ENV DEBIAN_FRONTEND=noninteractive

# --- System packages ------------------------------------------------------
# C++ toolchain + a couple of runtime conveniences. One RUN keeps everything
# in a single image layer; cleaning the apt cache in the same layer keeps
# the image small.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential \
        cmake \
        git \
        curl \
        ca-certificates \
        sudo \
        locales && \
    locale-gen en_US.UTF-8 && \
    rm -rf /var/lib/apt/lists/*

ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

# --- Non-root user matching the host --------------------------------------
# If a group/user with the requested ID already exists (Ubuntu 24.04 ships
# with a default 'ubuntu' user at UID 1000), reuse it instead of failing.
RUN if ! getent group ${USER_GID} >/dev/null; then \
        groupadd --gid ${USER_GID} ${USERNAME}; \
    fi && \
    if ! id -u ${USER_UID} >/dev/null 2>&1; then \
        useradd --uid ${USER_UID} --gid ${USER_GID} \
                --create-home --shell /bin/bash ${USERNAME}; \
    fi && \
    RESOLVED_USER=$(getent passwd ${USER_UID} | cut -d: -f1) && \
    echo "${RESOLVED_USER} ALL=(ALL) NOPASSWD:ALL" \
        > /etc/sudoers.d/${RESOLVED_USER} && \
    chmod 0440 /etc/sudoers.d/${RESOLVED_USER}

# --- Default user, working dir, and command -------------------------------
USER ${USER_UID}:${USER_GID}
WORKDIR /workspace

# Put the bind-mounted ~/.local/bin on $PATH so the `claude` symlink that
# lives in it is found without an extra /usr/local/bin mount. /home/dev is
# the canonical home; if the resolved user is 'ubuntu' (UID 1000 reuse), add
# /home/ubuntu/.local/bin too -- both are harmless if absent.
ENV PATH=/home/dev/.local/bin:/home/ubuntu/.local/bin:${PATH}

# Drop into an interactive shell by default. Override with e.g.
#   docker run ... claude-cpp-dev claude --version
CMD ["bash"]
