FROM debian:bookworm-slim

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Base tooling + Node.js LTS via NodeSource (nodejs ships npm).
# procps provides pgrep for the compose healthcheck.
# openssh-server runs a non-root sshd for laptop/IDE access (see sshd_config).
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    openssh-client \
    openssh-server \
    procps \
    python3 \
    python3-pip \
    tmux \
    && curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# Non-root user. GID 100 is Debian's "users" group, which matches Unraid's
# "users" group (also GID 100) that owns /mnt/user shares — so the container
# user can write to bind-mounted shares without chowning them away from
# nobody:users. UID 1000 is what the README's chown commands assume.
RUN useradd --create-home --uid 1000 --gid 100 --shell /bin/bash claude

# Default directory for `docker exec` shells and Remote Control sessions.
# Bind-mounted from the host at runtime.
RUN mkdir -p /workspace && chown claude:users /workspace

COPY --chmod=755 entrypoint.sh /entrypoint.sh

# Non-root sshd config (started by the entrypoint) and a profile.d snippet that
# lands interactive login shells in /workspace rather than /home/claude.
COPY --chmod=644 sshd_config /etc/ssh/sshd_config_claude
COPY --chmod=644 profile.d-workspace.sh /etc/profile.d/zz-workspace.sh

USER claude
WORKDIR /home/claude

# Official Claude Code installer: launcher at ~/.local/bin/claude, versioned
# binaries under ~/.local/share — baked into the image, NOT the volume.
# Remote Control needs >= 2.1.51, so fail the build if we got anything older.
RUN curl -fsSL https://claude.ai/install.sh | bash \
    && v="$(/home/claude/.local/bin/claude --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)" \
    && echo "Installed Claude Code ${v}" \
    && [ "$(printf '%s\n2.1.51\n' "${v}" | sort -V | head -1)" = "2.1.51" ]

# CLAUDE_CONFIG_DIR moves ~/.claude.json (OAuth account info, onboarding
# state, per-project workspace trust) into ~/.claude so it lands in the bind
# mount. Without it, workspace trust resets on every container recreation and
# the headless restart loop would hang at a trust prompt nobody can see.
#
# npm's global prefix and cache also point into ~/.claude so `npm install -g`
# survives image pulls. Declared as image ENV rather than entrypoint exports
# so `docker exec` shells inherit them too; pip gets the same treatment
# (PIP_BREAK_SYSTEM_PACKAGES bypasses Debian's PEP 668 marker).
#
# Deliberately NOT set anywhere in this image: DISABLE_TELEMETRY and
# CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC — either one makes the Remote
# Control eligibility check fail with "not yet enabled for your account".
ENV CLAUDE_CONFIG_DIR=/home/claude/.claude \
    NPM_CONFIG_PREFIX=/home/claude/.claude/npm-global \
    NPM_CONFIG_CACHE=/home/claude/.claude/npm-cache \
    PYTHONUSERBASE=/home/claude/.claude/python-user \
    PIP_USER=1 \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    PIP_CACHE_DIR=/home/claude/.claude/pip-cache
ENV PATH="/home/claude/.local/bin:/home/claude/.claude/npm-global/bin:/home/claude/.claude/python-user/bin:${PATH}"

WORKDIR /workspace

ENTRYPOINT ["/entrypoint.sh"]
