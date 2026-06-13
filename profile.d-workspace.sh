# Runs for interactive login shells (SSH logins, `docker exec -it … bash`, VS
# Code Remote-SSH terminals). The `zz-` filename makes it sort last in
# /etc/profile.d, so this PATH prepend wins over /etc/profile's default.
#
# SSH sessions don't inherit the image's ENV PATH the way `docker exec` does, so
# without this the claude / global-npm / pip-user binaries aren't found over SSH.
# (Non-interactive `ssh host '<cmd>'` is covered separately by SetEnv in
# sshd_config, since it doesn't source profile.d.)
export PATH="/home/claude/.local/bin:/home/claude/.claude/npm-global/bin:/home/claude/.claude/python-user/bin:$PATH"

# Land in the workspace rather than the home dir. Only for login shells that
# start in $HOME, so `ssh host '<command>'` and IDE bootstraps are untouched.
if [ "$PWD" = "$HOME" ] && [ -d /workspace ]; then
    cd /workspace || true
fi
