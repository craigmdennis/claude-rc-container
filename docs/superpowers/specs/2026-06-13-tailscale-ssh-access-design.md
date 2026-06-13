# Tailscale + SSH access for claude-rc-container

**Status:** Approved design, ready for implementation plan
**Date:** 2026-06-13

## Goal

Let the maintainer (a) drive Claude sessions from a phone as today, (b) SSH
into the container from a laptop for a native terminal / VS Code Remote-SSH
experience, and (c) view ad-hoc dev servers (`npm run dev`) from phone and
laptop, anywhere — without exposing anything to the home LAN or the public
internet.

Access is provided over Tailscale. Claude Remote Control is unchanged.

## Decisions (settled during brainstorming)

- **Tailscale integration:** Unraid 7's **built-in, host-level** Tailscale
  (Settings → Tailscale). No plugin, no sidecar container. The *host* joins the
  tailnet; the container is reached via the host's tailnet name/IP.
- **Exposure:** **Tailnet-only.** Published ports bind to the host's Tailscale
  IP, not all interfaces. Home-LAN devices that aren't on the tailnet cannot
  reach sshd or any dev server.
- **Cloudflare Tunnels:** Considered and rejected as the access path (per-service
  ingress config doesn't fit unpredictable dev ports; SSH needs `cloudflared` on
  every client, impractical on a phone; CF hostnames are public). Tailscale and
  the maintainer's existing CF tunnels coexist without interaction; CF remains
  available later for deliberately publishing a stable service.
- **SSH server:** runs as the non-root `claude` user inside the container, on
  port **2222**, **key-only** auth.

## Why Tailscale over the repo's original "no inbound" posture

The repo was built outbound-only: Remote Control registers with the Anthropic
API over HTTPS and polls for work, nothing listens for inbound traffic. This
design deliberately introduces a minimal inbound surface, scoped as tightly as
Docker allows: ports bound to a single (tailnet) interface, a non-root sshd that
can only ever log in as `claude`, key-only auth. Remote Control's outbound-only
behaviour is untouched.

## Access model (end state)

| From | Action | How |
|---|---|---|
| Phone (anywhere) | Drive Claude sessions | Claude app, unchanged |
| Phone (anywhere) | View dev server | Tailscale app on → `http://<host-tailnet-name>:5173` |
| Laptop | Native terminal / VS Code | `ssh claude@<host-tailnet-name> -p 2222` / Remote-SSH |
| Laptop | View dev server | Same URL, or VS Code auto port-forwarding |

## Changes

### 1. docker-compose.yml — first-ever `ports:` section

```yaml
ports:
  - "${TAILSCALE_IP:-127.0.0.1}:2222:2222"   # sshd
  - "${TAILSCALE_IP:-127.0.0.1}:5173:5173"   # Vite default
  - "${TAILSCALE_IP:-127.0.0.1}:3000:3000"   # Next / Express default
```

- `TAILSCALE_IP` comes from a gitignored `.env` (already gitignored). A committed
  `.env.example` documents it.
- **Fail-closed default:** if `.env` is missing, ports bind to `127.0.0.1` —
  loopback only. Nothing breaks, nothing is exposed; remote access simply won't
  work until `.env` is set, and the README explains this symptom.
- The existing "NOTE: no ports … never add a `ports:` section" comment is
  **replaced** with a comment explaining the new posture: inbound now exists, but
  only on the tailnet interface, and why the loopback default is safe.
- **Healthcheck is unchanged.** Remote Control remains the container's primary
  job; a dead sshd must NOT mark the container unhealthy.

### 2. Dockerfile — add sshd

- Add `openssh-server` to the apt install list.
- Bake a minimal `sshd_config` into the image with:
  - `Port 2222`
  - `PasswordAuthentication no`, `PubkeyAuthentication yes`,
    `PermitRootLogin no`
  - `HostKey /home/claude/.claude/ssh/ssh_host_ed25519_key` (and rsa) — host
    keys live in the **bind mount**, so they survive image rebuilds.
  - `AuthorizedKeysFile /home/claude/.claude/ssh/authorized_keys` — also in the
    bind mount; maintainer drops their laptop pubkey there once.
- sshd runs **as the `claude` user**, not root. A non-root sshd can only ever
  log a client in as that one user — matching the blast radius the repo already
  commits to. (Non-root sshd needs the host-key and config paths to be
  user-owned and readable, which the bind-mount location under
  `/home/claude/.claude` satisfies.)

### 3. entrypoint.sh — start sshd alongside the supervisor

Before the existing Remote Control loop:

1. `mkdir -p /home/claude/.claude/ssh` (in the persisted volume).
2. On first run, generate host keys into that dir if absent (ed25519 + rsa).
3. If `authorized_keys` is absent, **log a warning and skip starting sshd** —
   SSH simply won't be available until a key is added. Remote Control proceeds
   regardless.
4. Start sshd (e.g. `/usr/sbin/sshd -f <config>`), bound to all container
   interfaces (the host-side `ports:` binding is what restricts reachability to
   the tailnet IP).

sshd is **independent** of the Claude supervision loop: a Claude crash never
takes SSH down, and an sshd failure never affects Remote Control or the
healthcheck. The existing SIGTERM `shutdown()` trap should also stop sshd so
`docker stop` stays prompt.

### 4. README — host setup + workflow + security rewrite

**Host setup steps:**

1. Enable Tailscale in Unraid Settings, sign in, note the host's tailnet
   IP / MagicDNS name.
2. `cp .env.example .env` and set `TAILSCALE_IP` to the host's tailnet IP.
3. Drop the laptop's `id_ed25519.pub` into
   `claude-home/ssh/authorized_keys` (via the Unraid terminal).
4. Rebuild and `docker compose up -d`.

**Workflow notes:**

- VS Code Remote-SSH config snippet (`Host`, `HostName <tailnet-name>`,
  `User claude`, `Port 2222`).
- **Dev-server bind gotcha:** a dev server must listen on `0.0.0.0` *inside* the
  container or the published port shows nothing. Vite needs `--host` (or
  `server.host: true`); Next.js binds all interfaces by default.
- Run long-lived dev servers in their own tmux session
  (`tmux new -d -s dev 'npm run dev -- --host'`) so they outlive the Claude
  conversation that started them.

**Security section rewrite:** update the "outbound only" bullets honestly —
inbound now exists, scoped to tailnet-bound ports, served by a key-only,
non-root sshd. Document the one operational caveat below.

### 5. .env.example — new committed file

Documents `TAILSCALE_IP` with an example value and a one-line explanation of the
fail-closed default.

## Operational caveat (documented, not coded around)

Docker can only bind a published port to the Tailscale IP if Tailscale is up
when the container starts. On Unraid the built-in Tailscale service comes up
before Docker, so this is fine in normal operation. If Tailscale is ever
disabled on the host, the container won't start until `.env` is updated (or
removed, falling back to the loopback default). This is acceptable and is
called out in the README.

## Non-goals

- No Tailscale inside the container (host-level only).
- No per-container Tailscale / Unraid Docker-template migration (compose is
  retained).
- No HTTPS / Tailscale Serve for dev servers (plain HTTP over the tailnet is
  sufficient; can be added later if an HMR websocket needs it).
- No change to Remote Control, the supervision loop, spawn modes, or the
  healthcheck logic.

## Testing (from a tailnet device unless noted)

1. SSH login as `claude` on port 2222 succeeds and lands in `/workspace`.
2. `npm run dev -- --host` in a test Vite project is reachable at
   `http://<host>:5173` from the phone.
3. A non-tailnet LAN device gets connection-refused on 2222 / 5173 / 3000.
4. Remote Control session still shows green in the Claude app.
5. Container rebuild (`docker compose build --no-cache && up -d`) preserves SSH
   host keys — no "host key changed" warning on next SSH.
6. With `.env` absent, container starts and binds the three ports to 127.0.0.1
   (no remote reachability, no crash).
