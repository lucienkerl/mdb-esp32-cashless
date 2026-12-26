# scripts/

## sync-prod-to-dev.sh

Refreshes the **local Supabase CLI dev database** with **production data** so you
develop against realistic data. It clones prod `auth.users`/`auth.identities` +
all `public` data + `product-images`, so you log into dev with your **production
credentials**. Design: `docs/superpowers/specs/2026-05-29-prod-to-dev-data-sync-design.md`.

### Prerequisites
- A running local stack: `cd Docker && supabase start`
- Tools on PATH: `docker`, `ssh`, `rsync`, `curl`, `supabase` (no local `psql` needed)
- SSH access to the prod server

### Setup
```bash
cp scripts/sync-prod-to-dev.env.example scripts/sync-prod-to-dev.env
# edit scripts/sync-prod-to-dev.env (PROD_SSH, PROD_DIR, PROD_STORAGE_DIR)
```

### Run
```bash
./scripts/sync-prod-to-dev.sh            # prompts before replacing dev data
./scripts/sync-prod-to-dev.sh --dry-run  # preview — no writes (reads the dev DB catalog read-only to show the exact TRUNCATE)
./scripts/sync-prod-to-dev.sh --skip-images
./scripts/sync-prod-to-dev.sh --yes      # unattended (cron)
```
After it finishes, log in at http://localhost:3000 with your prod email/password.

### Safety
- Prod is **read-only** (pg_dump + rsync only).
- The restore can only target the local CLI container (`supabase_db_<project_id>`
  from `Docker/supabase/config.toml`) — it cannot point at a remote DB.
- The restore is one transaction; any error rolls back and leaves dev untouched.
- It does **not** use `supabase db reset`.
- Like the test sync, it keeps the dev DB's own push devices, notification settings,
  WhatsApp tables, API keys, integrations and Stripe/Anthropic keys and never takes
  prod's (see "What the test server keeps" below; same lists, same env overrides).
  Syncs before this version copied prod's: clear them once with
  `docker exec supabase_db_mdb-esp32-cashless psql -U postgres -c "DELETE FROM public.push_subscriptions; DELETE FROM public.notification_settings WHERE channel <> 'push';"`
  and replace any live Stripe keys in Settings.

### Scheduling (optional — a refresh overwrites local data, so opt in deliberately)
cron (weekly, Mon 04:00):
```cron
# 0 4 * * 1 cd /path/to/mdb-esp32-cashless && ./scripts/sync-prod-to-dev.sh --yes >> tmp/sync/cron.log 2>&1
```
macOS launchd: create `~/Library/LaunchAgents/com.vmflow.syncprod.plist` with a
`StartCalendarInterval` and `ProgramArguments` of `[/bin/bash, -lc, "cd /path && ./scripts/sync-prod-to-dev.sh --yes"]`,
then `launchctl load` it.

### Auth column-skew fallback
If a sync fails on the `auth.users`/`auth.identities` COPY (because prod runs a
newer GoTrue than your CLI), update your CLI (`supabase` upgrade) so the dev
schema is a superset of prod, then re-run. If you cannot upgrade, replace the
`--table=auth.users`/`--table=auth.identities` dumps with explicit-column
`\copy (SELECT <cols>) TO STDOUT` / `\copy <t>(<cols>) FROM STDIN` using the
stable column lists in the design spec (§ Assumptions & accepted risks).

## sync-prod-to-test.sh

Refreshes the **test server's** database + product images with **production data**.
Run it **on the test box** (from the repo checkout there). It pulls prod read-only
over SSH and does all destructive work locally against this box's own `Docker/`
stack, so you log into test with your **production credentials**.
Design: `docs/superpowers/specs/2026-06-08-prod-to-test-data-sync-design.md`.

### Prerequisites
- Run on the test server, where the full stack is up: `(cd Docker && docker compose up -d)`
- Tools on PATH: `docker`, `ssh`, `rsync`, `curl`
- This box has an (ideally read-only) SSH key authorised on the prod host
- Test has **at least** prod's migrations (the script aborts if prod has one test lacks;
  a test server ahead of prod, e.g. on a feature branch, is fine and is reported)

### Setup
```bash
cp scripts/sync-prod-to-test.env.example scripts/sync-prod-to-test.env
# edit: PROD_SSH, PROD_DIR, PROD_STORAGE_DIR, TEST_EXPECTED_DOMAIN
```

### Run
```bash
./scripts/sync-prod-to-test.sh            # prompts before replacing the test DB
./scripts/sync-prod-to-test.sh --dry-run  # runs the read-only guards + prints planned actions
./scripts/sync-prod-to-test.sh --skip-images
./scripts/sync-prod-to-test.sh --yes      # unattended (cron)
```

### What the test server keeps
The sync is about the business data (products, machines, sales, stock, users). The
test server's own devices, integrations and secrets survive it, and prod's never
reach the test server:

| Kept from test, not copied from prod | Why |
|---|---|
| `push_subscriptions` | Prod's tokens would send test pushes to the live apps; the test apps keep getting theirs |
| `notification_settings`, `notification_preferences` | Prod's email switches would mail real users from the test server |
| `whatsapp_%` (channels, secrets, chats, …) | No re-setup of the WhatsApp number after a sync (tables only exist on branches that have them) |
| `api_keys` | Test's own keys (e.g. a MagicMirror pointed at test) |
| `provider_settings` | Test's own integrations (deal sources, webhooks) |
| `companies.stripe_secret_key`, `stripe_publishable_key`, `stripe_webhook_secret`, `anthropic_api_key` | Prod's live Stripe keys must never run on test. A company that only exists on prod gets NULL here |

Kept rows whose user, company or machine did not come over from prod are dropped
(or unlinked where the foreign key is `ON DELETE SET NULL`). The run prints how many
rows of each table were kept. Both lists can be replaced in `sync-prod-to-test.env`
(`SYNC_KEEP_TABLES`, `SYNC_KEEP_COMPANY_COLUMNS`).

**Once, before the first run with this version:** syncs before it copied prod's push
tokens, notification switches and Stripe/Anthropic keys onto the test server, and
those copies would now be kept. Clear them once on the test box (`cd Docker`):
```bash
docker compose exec db psql -U postgres -d postgres -c "DELETE FROM public.push_subscriptions; DELETE FROM public.notification_settings WHERE channel <> 'push';"
```
then sign in once more in the test apps so they register again, and enter Stripe
**test** keys (or none) in the test server's Settings.

### Safety
- Prod is **read-only** (`pg_dump` + `rsync` + reading `$PROD_DIR/.env`).
- Layered guard before any write: (A) this box's `SUPABASE_PUBLIC_URL` must contain
  `TEST_EXPECTED_DOMAIN`; (B) prod's and test's `SUPABASE_PUBLIC_URL` must differ;
  (C) every migration in prod's `public._migrations` must also be applied on test, else it aborts.
- The restore is one transaction; any error rolls back and leaves the test DB untouched.
- The restore target is always this box's own compose `db` service — never a remote DB.
- It does **not** use `supabase db reset` and does **not** run migrations.

### Scheduling (optional — a refresh overwrites the test DB, so opt in deliberately)
cron on the test box (weekly, Mon 04:00):
```cron
# 0 4 * * 1 cd /path/to/mdb-esp32-cashless && ./scripts/sync-prod-to-test.sh --yes >> tmp/sync-test/cron.log 2>&1
```
