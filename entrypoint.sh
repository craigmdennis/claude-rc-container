#!/bin/bash
# Entrypoint for claude-rc-container.
#
# Unauthenticated: prints the one-time login instructions and idles so the
# container stays up for `docker exec`.
#
# Authenticated: runs `claude remote-control` inside a tmux session named
# "rc" and supervises it — Remote Control exits on its own after ~10 minutes
# of network loss, so any exit is followed by a 15s pause and a restart.
#
# Env vars:
#   RC_NAME      session name shown in the Claude app   (default: sakaar)
#   RC_WORKDIR   directory sessions run in              (default: /workspace)
#   RC_SPAWN     --spawn mode: same-dir|worktree|session (default: same-dir)
#   RC_CAPACITY  --capacity N, max concurrent sessions  (default: unset)
set -euo pipefail

CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
RC_NAME="${RC_NAME:-sakaar}"
RC_WORKDIR="${RC_WORKDIR:-/workspace}"
RC_SPAWN="${RC_SPAWN:-same-dir}"

log() {
    printf '[%s] [claude-rc] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

# As PID 1, bash ignores signals it has no handler for — without this trap,
# `docker stop` would hang for the grace period and then SIGKILL us.
shutdown() {
    log "stop signal received - shutting down"
    tmux kill-server 2>/dev/null || true
    exit 0
}
trap shutdown SIGTERM SIGINT

# Remote Control only works with claude.ai OAuth. A stray API key both fails
# the eligibility check and outranks the OAuth credentials in the volume, and
# the telemetry kill-switches make eligibility fail with "Remote Control is
# not yet enabled for your account" — drop all three rather than start a
# session that can never connect.
for var in ANTHROPIC_API_KEY DISABLE_TELEMETRY CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC; do
    if [ -n "${!var:-}" ]; then
        log "WARNING: ${var} is set - it breaks Remote Control; unsetting it for this container"
        unset "${var}"
    fi
done

# The volume is only mounted at runtime, so the directories the persistence
# env vars (NPM_CONFIG_PREFIX, NPM_CONFIG_CACHE, PYTHONUSERBASE, ...) point
# at have to be created here, not at image build time.
mkdir -p "${NPM_CONFIG_PREFIX:-${CLAUDE_HOME}/npm-global}/bin" \
         "${NPM_CONFIG_CACHE:-${CLAUDE_HOME}/npm-cache}" \
         "${PYTHONUSERBASE:-${CLAUDE_HOME}/python-user}/bin" \
         "${PIP_CACHE_DIR:-${CLAUDE_HOME}/pip-cache}"

# `docker compose run --rm claude-rc <cmd>` passthrough, e.g. for the
# one-time `claude` login before the supervisor has credentials to run with.
if [ "$#" -gt 0 ]; then
    exec "$@"
fi

if [ ! -f "${CLAUDE_HOME}/.credentials.json" ]; then
    cat <<EOF
=====================================================================
 No Claude Code credentials found at:
   ${CLAUDE_HOME}/.credentials.json

 One-time setup (from the Unraid terminal):

   1. docker exec -it claude-rc claude
   2. Inside Claude Code, run /login and pick the claude.ai
      subscription option (NOT the API/Console option).
   3. Open the printed URL in any browser, approve, and paste the
      code back into the terminal.
   4. Accept the workspace trust prompt for /workspace.
   5. Exit Claude Code (Ctrl-C twice), then:
        docker compose restart

 This container will idle until then. The healthcheck reports
 unhealthy in this state - that is expected.
=====================================================================
EOF
    # Interruptible idle: `wait` lets the SIGTERM trap fire immediately,
    # where a foreground `sleep infinity` would block it.
    sleep infinity &
    wait $!
fi

cmd=(claude remote-control --name "${RC_NAME}" --spawn "${RC_SPAWN}")
if [ -n "${RC_CAPACITY:-}" ]; then
    cmd+=(--capacity "${RC_CAPACITY}")
fi

log "supervising: ${cmd[*]} (workdir: ${RC_WORKDIR})"

while true; do
    # The tmux pane gives claude a pty and keeps the session attachable for
    # debugging (docker exec -it claude-rc tmux attach -t rc). When claude
    # exits, the pane dies and the session disappears — that is the signal
    # the supervisor loop waits on.
    tmux new-session -d -s rc -c "${RC_WORKDIR}" "$(printf '%q ' "${cmd[@]}")"
    # Mirror pane output (session URL, connection status) into the container
    # log: this script is PID 1, so its fd 1 is what `docker logs` shows.
    tmux pipe-pane -t rc -o 'cat >> /proc/1/fd/1' 2>/dev/null || true
    log "claude remote-control started in tmux session 'rc'"
    while tmux has-session -t rc 2>/dev/null; do
        sleep 5
    done
    log "claude remote-control exited - restarting in 15s"
    sleep 15
done
