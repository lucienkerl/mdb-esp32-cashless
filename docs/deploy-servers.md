# Deploying the test and production server from GitHub Actions

The **Deploy Servers** workflow (`.github/workflows/deploy-servers.yml`)
SSHes into the server you pick when starting it (`test` or `production`) and
runs
`Docker/update.sh` there — the same thing you would do by hand:

```bash
cd <repo>/Docker && bash update.sh [--no-frontend|--rebuild-all|--pull-all]
```

It is started by hand only (Actions → Deploy Servers → Run workflow) and
pulls whatever branch the server's clone has checked out (`git pull --ff-only`
inside `update.sh`).

The **test** server is only reachable inside the tailnet, so for `test` the run
first joins the tailnet as an ephemeral node. The **production** server is
public; that run connects to it directly and does not use Tailscale.

## Visibility in a public repository

This repository is public. GitHub has no way to hide one workflow from the
public, so:

| Visible to anyone | Not visible |
|---|---|
| this workflow file and the doc you are reading | secrets (hosts, users, paths, keys) — masked in logs |
| that a run happened, who started it, success/failure | `update.sh`'s output: it stays in `~/vmflow-deploy-<timestamp>.log` on the server unless you tick `show_log` |
| the commit range a run deployed (commits are public anyway) | |

Who can **start** it: `workflow_dispatch` needs write access to the repository,
and the job also refuses anyone who is not the repository owner. Forks and pull
requests never get the environment's secrets.

If even the run list should be private, move this workflow into a private
repository; it does not depend on anything in this one except the server-side
clone.

## One-time setup

### 1. Tailscale (test server only)

1. In the tailnet policy file, let a `tag:ci` exist and reach the test server
   on port 22, for example:

   ```jsonc
   "tagOwners": { "tag:ci": ["autogroup:admin"] },
   // grants / acls:
   { "src": ["tag:ci"], "dst": ["<test server>"], "ip": ["tcp:22"] }
   ```

2. Admin console → Settings → OAuth clients → *Generate OAuth client* with the
   **Auth Keys: write** scope and tag `tag:ci`. Note the client id and secret.

Nodes joined by the action are ephemeral and disappear after the run.

### 2. On each server

```bash
# as the user that owns the clone and can run docker (docker group)
ssh-keygen -t ed25519 -f deploy_key -N '' -C github-deploy   # on your own machine, once
cat deploy_key.pub >> ~/.ssh/authorized_keys                  # on each server
# use a separate key pair for production
```

For **test**, use the server's **tailnet** name or 100.x address as the host,
so the connection goes through Tailscale and port 22 does not have to be public.
For **production**, use its public host name. GitHub's runners connect from
changing addresses, so the prod SSH port has to accept connections from the
internet: keep password login off (`PasswordAuthentication no`) there.

The known-hosts line (from your machine, on the tailnet for the test server):

```bash
ssh-keyscan -t ed25519 [-p <port>] <host>   # once per server
```

### 3. GitHub environments and secrets

Shortcut: `bash scripts/setup-deploy-environments.sh` (GitHub CLI, logged in as
the owner) creates both environments as described below, with every secret set
to the placeholder `CHANGE_ME`; then only replace the values. A run refuses to
start while a secret it needs is still `CHANGE_ME`.

Repository → Settings → Environments → create **two** environments, so test and
production never share a key:

- `test`: *Deployment branches and tags* → **Selected branches** → `main`.
  No reviewer needed (the owner check already applies).
- `production`: same branch rule, plus **Required reviewers** → yourself (leave
  *Prevent self-review* off). A production run then waits for one more click
  ("Review deployments") before it touches the server.

Add these **environment secrets** to each (same names, different values). Give
`production` its own deploy key; it needs no Tailscale secrets.

| Secret | Value |
|---|---|
| `TS_OAUTH_CLIENT_ID` | Tailscale OAuth client id (`test` only) |
| `TS_OAUTH_SECRET` | Tailscale OAuth client secret (`test` only) |
| `SSH_PRIVATE_KEY` | the whole private key file (`deploy_key`) |
| `SSH_KNOWN_HOSTS` | the `ssh-keyscan` output for that server |
| `SSH_HOST` | test: tailnet name or 100.x IP; production: public host name |
| `SSH_PORT` | optional, default `22` |
| `SSH_USER` | SSH user on the server |
| `DEPLOY_DIR` | path of the repository clone (the folder that contains `Docker/`) |

## Running it

Inputs: `target` (`test`, `production`), `update_flags` (one of `update.sh`'s
flags) and `show_log` (prints the full output into the public log — leave it off
unless you are debugging). Two runs for the same target queue instead of
overlapping.

`update.sh` runs without a terminal, so its interactive questions (e.g. a new
`SITE_URL`) are skipped with a warning; answer them once by hand on the server.
