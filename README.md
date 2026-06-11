# claude-rc-container

Run Claude Code's official [Remote Control](https://code.claude.com/docs/en/remote-control) feature persistently on an Unraid server, so you can drive sessions from the Claude mobile app with no laptop open.

The container runs `claude remote-control` in a supervised tmux session. Remote Control makes outbound HTTPS connections only; nothing listens for inbound traffic, so there are no ports, no reverse proxy, and no tunnel involved. If the process exits (it does this by design after roughly 10 minutes of network loss), the supervisor restarts it 15 seconds later and the session re-registers.

Four files do all the work:

| File | What it does |
| --- | --- |
| `Dockerfile` | Debian slim + Node LTS, Python, git, tmux; Claude Code via the official installer; non-root `claude` user |
| `entrypoint.sh` | Prints login instructions until you've authenticated, then supervises `claude remote-control` in tmux |
| `docker-compose.yml` | Bind mounts, healthcheck, restart policy. No ports. |
| `README.md` | You are here |

## Prerequisites

- Unraid 6.12 or later.
- The **Compose Manager** plugin from Community Applications (Apps tab, search "Compose Manager", by dcflachs). Stock Unraid does not ship `docker compose`; this plugin provides it, plus a UI for managing stacks.
- A **Claude Pro or Max subscription**. Remote Control authenticates through claude.ai OAuth; API keys do not work with it. (Team and Enterprise plans work too, but an admin has to enable the Remote Control toggle first.)
- The Claude mobile app ([iOS](https://apps.apple.com/us/app/claude-by-anthropic/id6473753684) / [Android](https://play.google.com/store/apps/details?id=com.anthropic.claude)) signed in to the same account.

All commands below run in the Unraid terminal (the `>_` icon in the top-right of the web UI, or SSH).

## 1. Create the appdata directories

```bash
mkdir -p /mnt/user/appdata/claude-rc/claude-home
chown -R 1000:100 /mnt/user/appdata/claude-rc/claude-home
```

The container runs as a non-root user with UID 1000 and GID 100 (which matches Unraid's `users` group), so the directory has to be writable by that user before first start.

`claude-home` holds everything that must survive container recreation: OAuth credentials, Claude Code settings, workspace trust, and any global npm/pip packages Claude installs while working.

You also need a projects directory to mount as the workspace. If you don't already have one:

```bash
mkdir -p /mnt/user/projects
```

Existing Unraid shares are typically owned `nobody:users` with group write access, which the container user (a member of `users`) can use as-is. If Claude hits permission errors writing to a project, fix that share with `chmod -R g+rw /mnt/user/projects`.

## 2. Clone and build

```bash
cd /mnt/user/appdata/claude-rc
git clone https://github.com/craigmdennis/claude-rc-container.git
cd claude-rc-container
docker compose build
```

The build installs the latest Claude Code release and fails if it is older than v2.1.51 (the minimum for Remote Control).

If you prefer managing the stack from the Compose Manager UI instead: **Docker → Compose → Add New Stack**, name it `claude-rc`, then point its compose file at this clone (or paste the contents of `docker-compose.yml` and set the build context to `/mnt/user/appdata/claude-rc/claude-rc-container`).

Before building, open `docker-compose.yml` and check the two bind mounts match your setup. The defaults are:

```yaml
- /mnt/user/appdata/claude-rc/claude-home:/home/claude/.claude
- /mnt/user/projects:/workspace
```

Change `/mnt/user/projects` if your code lives elsewhere. Mount only what Claude should touch; you can add read-only reference mounts with `:ro` (there's a commented example in the file).

## 3. One-time authentication

Start the container. With no credentials yet, it prints setup instructions and idles:

```bash
docker compose up -d
docker compose logs
```

Now open an interactive Claude Code session inside it:

```bash
docker exec -it claude-rc claude
```

(Equivalent alternative if you'd rather not start the stack first: `docker compose run --rm claude-rc claude`.)

Inside Claude Code:

1. Run `/login` and pick the **claude.ai account** option, not the Console/API option. Remote Control refuses API authentication.
2. Claude prints a URL. Open it in any browser on any device (your phone is fine; the browser doesn't need to be on the server), approve the login, and paste the resulting code back into the terminal.
3. You'll be asked whether to trust the files in `/workspace`. Accept. Remote Control will not start sessions in an untrusted directory, and this answer is persisted in `claude-home` so you only do it once.
4. Exit Claude Code (Ctrl-C twice), then restart the container so the entrypoint picks up the credentials:

```bash
docker compose restart
```

Credentials land in `/mnt/user/appdata/claude-rc/claude-home/.credentials.json` and survive rebuilds, image updates, and container recreation.

## 4. Start the service

```bash
docker compose up -d
docker compose logs -f
```

Within a few seconds the log shows the supervisor starting Claude, followed by Claude's own output including the session URL:

```
[2026-06-11 10:42:01] [claude-rc] supervising: claude remote-control --name sakaar --spawn same-dir (workdir: /workspace)
[2026-06-11 10:42:01] [claude-rc] claude remote-control started in tmux session 'rc'
```

Look for the `claude.ai/code` session URL and the Remote Control active/waiting status in the mirrored output. Once you see it, the container is healthy (`docker ps` shows `(healthy)` after the first check passes) and you're done at the server.

Tune behaviour through the environment variables in `docker-compose.yml`:

| Variable | Default | Effect |
| --- | --- | --- |
| `RC_NAME` | `sakaar` | Session name shown in the Claude app |
| `RC_WORKDIR` | `/workspace` | Directory sessions run in |
| `RC_SPAWN` | `same-dir` | `same-dir`, `worktree` (one git worktree per session; workdir must be a git repo), or `session` (single session) |
| `RC_CAPACITY` | unset (claude's default is 32) | Max concurrent sessions; not valid with `RC_SPAWN=session` |

## 5. Connect from your phone

1. Open the Claude app and tap **Code** in the navigation.
2. Find the session by name (`sakaar` by default). A computer icon with a **green dot** means it's online.
3. Tap it and start typing. The session runs on your server with your real filesystem; the phone is just a window into it.

To get push notifications when Claude finishes something or needs a decision: attach to the session (or run `docker exec -it claude-rc claude`), run `/config`, and enable **Push when Claude decides**. If `/config` shows "No mobile registered", open the Claude app on your phone once so it refreshes its push token.

## 6. Verify auto-recovery

The whole point of this container is that the session comes back by itself. Prove it:

```bash
docker compose restart
docker compose logs -f
```

You should see the supervisor start Claude again and a fresh session URL appear. In the Claude app, the session shows a green dot again within a minute or so. The same recovery happens unattended after power cuts (`restart: unless-stopped`), Unraid array restarts, and the ~10-minute network-loss timeout described below.

## Maintenance

**Updating Claude Code.** The CLI is baked into the image at build time, so update by rebuilding:

```bash
cd /mnt/user/appdata/claude-rc/claude-rc-container
docker compose build --no-cache
docker compose up -d
```

`--no-cache` forces the installer layer to re-run and fetch the latest release. Your login and settings live in the bind mount, so no re-authentication is needed.

**Attaching locally for debugging.** The live Claude process runs in a tmux session named `rc`:

```bash
docker exec -it claude-rc tmux attach -t rc
```

Detach with `Ctrl-b` then `d`. Don't exit Claude from inside tmux unless you want to watch the supervisor restart it (which is also a fine way to test the loop). For a plain shell instead: `docker exec -it claude-rc bash`.

**Backups.** Everything that matters is in one directory:

```bash
tar czf /mnt/user/backups/claude-rc-home-$(date +%F).tar.gz \
    -C /mnt/user/appdata/claude-rc claude-home
```

Note the archive contains `.credentials.json`, which is a live login to your Claude account; store it like a password. The CA Appdata Backup plugin covers this directory too if you already use it.

## Troubleshooting

**"Remote Control requires a claude.ai subscription"**: you're authenticated with the wrong method. This happens when `/login` was done with a Console/API account, or when `ANTHROPIC_API_KEY` is set in the environment. Run `docker exec -it claude-rc claude`, then `/logout` and `/login`, and pick the claude.ai option. (The entrypoint already unsets `ANTHROPIC_API_KEY` defensively if something injects it.)

**"Remote Control is not yet enabled for your account"**: the eligibility check is failing, almost always because `DISABLE_TELEMETRY` or `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` is set somewhere. Remote Control needs Claude Code's "non-essential" traffic enabled; those variables are deliberately absent from this image and the entrypoint strips them if the environment injects them, so check for an `environment:` line you added yourself or a global Docker config. If neither is set, `/logout` then `/login` to refresh the cached account info.

**Session vanished from the app after a network outage**: expected behaviour. If the server is up but can't reach the network for more than about 10 minutes, the `claude remote-control` process times out and exits. The supervisor in this container notices within 5 seconds, waits 15, and starts a fresh one, which registers a new session under the same name. So after any outage you may see the old session disappear and a new one with a green dot take its place; check `docker compose logs` and you'll find a timestamped restart line.

**Stuck at a trust prompt / sessions won't start after changing mounted paths**: workspace trust is recorded per directory path. If you change which host directory is mounted at `/workspace` (or change `RC_WORKDIR`), the new path is untrusted and the headless loop hangs at a prompt you can't see. Attach and answer it once:

```bash
docker exec -it claude-rc tmux attach -t rc
```

Accept the trust dialog, detach with `Ctrl-b d`, and it won't ask again for that path.

**Container shows (unhealthy)**: the healthcheck requires the tmux session and the claude process to both be alive. Before the one-time login this is the normal state, since the entrypoint idles waiting for credentials. After login, an unhealthy container means the supervisor loop isn't keeping Claude up; `docker compose logs -f` will show why (most often a revoked login, fixed by redoing step 3).

## Security model

- **Outbound only.** Remote Control registers with the Anthropic API over HTTPS and polls for work. The container never listens on a port, the compose file publishes none, and there is no reverse proxy or Cloudflare Tunnel to configure. Your firewall needs nothing beyond ordinary outbound 443.
- **Transport.** All traffic between your phone and the container travels through the Anthropic API over TLS, using short-lived, single-purpose credentials. There is no direct phone-to-server connection.
- **Blast radius.** Claude runs as a non-root user inside the container and can only reach what you mount. The defaults give it `claude-home` and your projects share; anything mounted `:ro` is readable but never writable; anything not mounted does not exist as far as Claude is concerned. Granting access to more of the server is a deliberate edit to `docker-compose.yml`, not something that can happen from a phone session.
- **Credentials.** The OAuth credential file in `claude-home` is the one secret in this setup. It stays on the array, never leaves the container except as TLS-protected API authentication, and is the thing to protect in backups.

## License

[MIT](LICENSE)
