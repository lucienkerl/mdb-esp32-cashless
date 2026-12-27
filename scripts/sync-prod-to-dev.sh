#!/usr/bin/env bash
# sync-prod-to-dev.sh — refresh the local Supabase CLI dev DB with production data.
# Design: docs/superpowers/specs/2026-05-29-prod-to-dev-data-sync-design.md
# Portable to macOS system bash 3.2 — no bash-4-only features.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_TOML="$REPO_ROOT/Docker/supabase/config.toml"
SUPABASE_PROJECT_DIR="$REPO_ROOT/Docker"
ENV_FILE="$SCRIPT_DIR/sync-prod-to-dev.env"
WORKDIR="$REPO_ROOT/tmp/sync"

# Flag defaults
ASSUME_YES=false
CLEAN_CACHE=false
KEEP_DUMPS=false
SKIP_IMAGES=false
DRY_RUN=false

# What the dev DB keeps of its own across a sync (same lists as sync-prod-to-test.sh). The sync is about the
# business data (products, machines, sales, stock); the dev DB's own
# devices, integrations and secrets must survive it, and prod's must never
# reach it (prod's push tokens would send dev pushes to the live apps,
# its live Stripe keys would take real payments). Both lists can be replaced
# in sync-prod-to-dev.env.
#   SYNC_KEEP_TABLES: public tables whose rows stay as they are in dev and are
#     not copied from prod. Names, '%' as the only wildcard. A name that matches
#     no table is fine (the WhatsApp tables only exist on some branches).
#   SYNC_KEEP_COMPANY_COLUMNS: companies columns that keep the dev value; a
#     company that only exists on prod gets NULL there, never prod's value.
SYNC_KEEP_TABLES_DEFAULT="push_subscriptions notification_settings notification_preferences api_keys provider_settings whatsapp_%"
SYNC_KEEP_COMPANY_COLUMNS_DEFAULT="stripe_secret_key stripe_publishable_key stripe_webhook_secret anthropic_api_key"
SYNC_KEEP_TABLES="${SYNC_KEEP_TABLES:-}"
SYNC_KEEP_COMPANY_COLUMNS="${SYNC_KEEP_COMPANY_COLUMNS:-}"

# DEV_DB_CONTAINER is resolved in preflight()
DEV_DB_CONTAINER=""

# ---------- pure helpers (unit-tested in scripts/test/test-sync-helpers.sh) ----------

mime_for() {
  # $1 = filename/object name → echoes a Content-Type
  local lower
  lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    *.png)        echo "image/png" ;;
    *.jpg|*.jpeg) echo "image/jpeg" ;;
    *.webp)       echo "image/webp" ;;
    *)            echo "application/octet-stream" ;;
  esac
}

dev_db_container() {
  # $1 = path to config.toml → echoes the local CLI db container name
  local cfg="$1" pid
  pid="$(grep -E '^[[:space:]]*project_id[[:space:]]*=' "$cfg" | head -n1 | cut -d'"' -f2 || true)"
  if [[ -z "$pid" ]]; then
    echo "ERROR: project_id not found in $cfg" >&2
    return 1
  fi
  echo "supabase_db_${pid}"
}

dump_looks_like_sql() {
  # $1 = path to a dump file. Returns 0 if it looks like pg_dump SQL output.
  local f="$1" line
  [[ -s "$f" ]] || return 1
  line="$(grep -m1 -vE '^[[:space:]]*$' "$f" 2>/dev/null || true)"
  [[ "$line" =~ ^(SET|SELECT|--|\\) ]]
}

build_truncate_stmt() {
  # $1 = comma-separated list of fully-qualified public tables
  # → one TRUNCATE covering all public tables + auth.users (CASCADE clears auth internals).
  # No RESTART IDENTITY: CASCADE reaches auth-owned sequences (e.g. refresh_tokens_id_seq)
  # that the non-superuser `postgres` role cannot reset; public sequence values are restored
  # by the setval() calls already present in the data-only dump.
  printf 'TRUNCATE %s, auth.users CASCADE;' "$1"
}

valid_keep_list() {
  # $1 = space-separated names. rc 0 only for lowercase identifiers with
  # optional '%' wildcards — they end up in an ssh command line and in SQL.
  local item
  for item in $1; do
    [[ "$item" =~ ^[a-z_][a-z0-9_%]*$ ]] || return 1
  done
}

build_keep_dump_args() {
  # $1 = space-separated keep patterns → pg_dump args that leave their data out
  # of prod's dump (pg_dump pattern syntax: '*' instead of '%'). A pattern that
  # matches nothing is not an error for --exclude-table-data.
  local item out=""
  for item in $1; do
    out="$out --exclude-table-data='public.${item//%/*}'"
  done
  printf '%s' "${out# }"
}

sql_like_array() {
  # $1 = space-separated keep patterns → SQL text[] literal for LIKE ANY,
  # with '_' escaped so only '%' is a wildcard.
  local item out=""
  for item in $1; do
    out="$out,'${item//_/\\_}'"
  done
  printf "ARRAY[%s]::text[]" "${out#,}"
}

sql_name_array() {
  # $1 = space-separated names → SQL text[] literal.
  local item out=""
  for item in $1; do out="$out,'$item'"; done
  printf "ARRAY[%s]::text[]" "${out#,}"
}

build_keep_save_sql() {
  # $1 = keep table patterns, $2 = kept companies columns. Runs inside the
  # restore transaction BEFORE the TRUNCATE: copies the kept rows and the kept
  # companies columns into temp tables that vanish at COMMIT.
  cat <<SQL
DO \$sync_keep\$
DECLARE
  v_patterns text[] := $(sql_like_array "$1");
  v_cols     text[] := $(sql_name_array "$2");
  v_list     text;
  r          record;
BEGIN
  CREATE TEMP TABLE _sync_kept (tbl text PRIMARY KEY, n bigint) ON COMMIT DROP;
  FOR r IN
    SELECT c.relname
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND NOT c.relispartition
       AND c.relname LIKE ANY (v_patterns)
     ORDER BY c.relname
  LOOP
    EXECUTE format('CREATE TEMP TABLE %I ON COMMIT DROP AS SELECT * FROM public.%I',
                   '_sync_keep_' || r.relname, r.relname);
    INSERT INTO _sync_kept (tbl) VALUES (r.relname);
  END LOOP;

  SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) INTO v_list
    FROM pg_attribute
   WHERE attrelid = 'public.companies'::regclass AND attnum > 0 AND NOT attisdropped
     AND attname = ANY (v_cols);
  PERFORM set_config('vmflow_sync.company_cols', coalesce(v_list, ''), true);
  EXECUTE format('CREATE TEMP TABLE _sync_company_secrets ON COMMIT DROP AS SELECT id%s FROM public.companies',
                 CASE WHEN v_list IS NULL THEN '' ELSE ', ' || v_list END);
END
\$sync_keep\$;
SQL
}

build_keep_restore_sql() {
  # Runs inside the restore transaction AFTER prod's data is in: puts the kept
  # rows back, drops (or, for ON DELETE SET NULL, unlinks) kept rows whose
  # user / company / machine did not come over from prod — triggers and FKs
  # are off during the restore, so nothing else would — moves serial and
  # identity sequences past the kept rows, and puts the kept companies columns
  # back (NULL for companies that are new from prod).
  cat <<'SQL'
DO $sync_restore$
DECLARE
  r         record;
  k         record;
  v_cols    text;
  v_cond    text;
  v_nn      text;
  v_set     text;
  v_n       bigint;
  v_changed bigint;
  v_dropped bigint := 0;
  v_pass    int := 0;
  v_max     bigint;
BEGIN
  FOR r IN SELECT tbl FROM _sync_kept ORDER BY tbl LOOP
    SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY a.attnum) INTO v_cols
      FROM pg_attribute a
     WHERE a.attrelid = format('public.%I', r.tbl)::regclass
       AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = '';
    EXECUTE format('INSERT INTO public.%1$I (%2$s) OVERRIDING SYSTEM VALUE SELECT %2$s FROM %3$I',
                   r.tbl, v_cols, '_sync_keep_' || r.tbl);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    UPDATE _sync_kept SET n = v_n WHERE tbl = r.tbl;
  END LOOP;

  -- Repeat until stable: dropping a conversation orphans its messages.
  LOOP
    v_changed := 0;
    FOR k IN
      SELECT con.conrelid::regclass AS child, con.confrelid::regclass AS parent, con.confdeltype,
             ARRAY(SELECT a.attname FROM unnest(con.conkey) WITH ORDINALITY x(attnum, i)
                     JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = x.attnum
                    ORDER BY x.i) AS ccols,
             ARRAY(SELECT a.attname FROM unnest(con.confkey) WITH ORDINALITY x(attnum, i)
                     JOIN pg_attribute a ON a.attrelid = con.confrelid AND a.attnum = x.attnum
                    ORDER BY x.i) AS pcols
        FROM pg_constraint con
        JOIN pg_class c ON c.oid = con.conrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE con.contype = 'f' AND n.nspname = 'public'
         AND c.relname IN (SELECT tbl FROM _sync_kept)
    LOOP
      SELECT string_agg(format('p.%I = t.%I', k.pcols[i], k.ccols[i]), ' AND '),
             string_agg(format('t.%I IS NOT NULL', k.ccols[i]), ' AND '),
             string_agg(format('%I = NULL', k.ccols[i]), ', ')
        INTO v_cond, v_nn, v_set
        FROM generate_subscripts(k.ccols, 1) AS i;
      IF k.confdeltype = 'n' THEN
        EXECUTE format('UPDATE %s t SET %s WHERE %s AND NOT EXISTS (SELECT 1 FROM %s p WHERE %s)',
                       k.child, v_set, v_nn, k.parent, v_cond);
      ELSE
        EXECUTE format('DELETE FROM %s t WHERE %s AND NOT EXISTS (SELECT 1 FROM %s p WHERE %s)',
                       k.child, v_nn, k.parent, v_cond);
      END IF;
      GET DIAGNOSTICS v_n = ROW_COUNT;
      v_changed := v_changed + v_n;
      v_dropped := v_dropped + v_n;
    END LOOP;
    EXIT WHEN v_changed = 0;
    v_pass := v_pass + 1;
    IF v_pass > 20 THEN RAISE EXCEPTION 'sync: kept rows still point at missing rows after 20 passes'; END IF;
  END LOOP;

  FOR k IN
    SELECT s.tbl, a.attname, pg_get_serial_sequence(format('public.%I', s.tbl), a.attname) AS seq
      FROM _sync_kept s
      JOIN pg_attribute a ON a.attrelid = format('public.%I', s.tbl)::regclass
     WHERE a.attnum > 0 AND NOT a.attisdropped
       AND pg_get_serial_sequence(format('public.%I', s.tbl), a.attname) IS NOT NULL
  LOOP
    EXECUTE format('SELECT max(%I)::bigint FROM public.%I', k.attname, k.tbl) INTO v_max;
    IF v_max IS NOT NULL THEN
      PERFORM setval(k.seq, GREATEST(v_max, coalesce(pg_sequence_last_value(k.seq::regclass), 0)));
    END IF;
  END LOOP;

  v_cols := current_setting('vmflow_sync.company_cols');
  IF v_cols <> '' THEN
    EXECUTE format('UPDATE public.companies c SET (%1$s) = (SELECT %1$s FROM _sync_company_secrets k WHERE k.id = c.id)',
                   v_cols);
  END IF;

  FOR r IN SELECT s.tbl, s.n FROM _sync_kept s ORDER BY s.tbl LOOP
    RAISE NOTICE 'sync: kept rows of %: %', r.tbl, r.n;
  END LOOP;
  RAISE NOTICE 'sync: kept rows dropped or unlinked (their user/company/machine is gone): %', v_dropped;
  RAISE NOTICE 'sync: companies columns kept: %', coalesce(nullif(v_cols, ''), '(none)');
END
$sync_restore$;
SQL
}

build_restore_sql() {
  # $1 = truncate stmt, $2 = auth dump, $3 = public dump, $4 = keep patterns,
  # $5 = kept companies columns → the whole restore transaction on stdout.
  echo "BEGIN;"
  echo "SET session_replication_role = replica;"
  build_keep_save_sql "$4" "$5"
  echo "$1"
  cat "$2"
  cat "$3"
  # pg_dump's preamble sets client_min_messages = warning; the summary is NOTICE.
  echo "SET client_min_messages = notice;"
  build_keep_restore_sql
  echo "SET session_replication_role = default;"
  echo "COMMIT;"
}

# ---------- integration phases (verified via --dry-run, not unit-tested) ----------

preflight() {
  local tool ans=""
  for tool in docker rsync ssh curl supabase; do
    command -v "$tool" >/dev/null 2>&1 \
      || { echo "ERROR: required tool not found on PATH: $tool" >&2; exit 1; }
  done

  [[ -f "$ENV_FILE" ]] || {
    echo "ERROR: config not found: $ENV_FILE" >&2
    echo "       Copy scripts/sync-prod-to-dev.env.example and fill it in." >&2
    exit 1; }
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  : "${PROD_SSH:?set PROD_SSH in $ENV_FILE}"
  : "${PROD_DIR:?set PROD_DIR in $ENV_FILE}"
  : "${PROD_STORAGE_DIR:?set PROD_STORAGE_DIR in $ENV_FILE}"
  : "${DEV_SUPABASE_URL:?set DEV_SUPABASE_URL in $ENV_FILE}"
  [[ -n "$SYNC_KEEP_TABLES" ]]          || SYNC_KEEP_TABLES="$SYNC_KEEP_TABLES_DEFAULT"
  [[ -n "$SYNC_KEEP_COMPANY_COLUMNS" ]] || SYNC_KEEP_COMPANY_COLUMNS="$SYNC_KEEP_COMPANY_COLUMNS_DEFAULT"
  valid_keep_list "$SYNC_KEEP_TABLES" && valid_keep_list "$SYNC_KEEP_COMPANY_COLUMNS" || {
    echo "ERROR: SYNC_KEEP_TABLES / SYNC_KEEP_COMPANY_COLUMNS may only hold lowercase names (and '%')." >&2
    exit 1; }
  echo "    kept from dev: tables [$SYNC_KEEP_TABLES], companies columns [$SYNC_KEEP_COMPANY_COLUMNS]"

  # Dev guard: target is resolved purely from local config.toml → local container only.
  DEV_DB_CONTAINER="$(dev_db_container "$CONFIG_TOML")"
  docker ps --format '{{.Names}}' | grep -qx "$DEV_DB_CONTAINER" || {
    echo "ERROR: dev DB container '$DEV_DB_CONTAINER' is not running." >&2
    echo "       Start the local stack first: (cd Docker && supabase start)" >&2
    exit 1; }
  docker exec "$DEV_DB_CONTAINER" pg_isready -U postgres >/dev/null 2>&1 || {
    echo "ERROR: dev DB not accepting connections in $DEV_DB_CONTAINER" >&2; exit 1; }

  echo "==> Applying any pending migrations to the dev DB (non-destructive)..."
  # Use --workdir (NOT `cd`): the Bun-based supabase CLI parses ./supabase/.env
  # strictly line-by-line in the cwd-resolution path and rejects multi-line values
  # (e.g. a PEM APNS_PRIVATE_KEY); the --workdir path avoids that parse.
  supabase --workdir "$SUPABASE_PROJECT_DIR" migration up || {
    echo "ERROR: 'supabase migration up' failed" >&2; exit 1; }

  if ! $ASSUME_YES && ! $DRY_RUN; then
    echo ""
    echo "This will REPLACE the data in your local dev DB with production data,"
    echo "except the kept tables and companies columns listed above"
    echo "  container : $DEV_DB_CONTAINER"
    echo "  source    : $PROD_SSH (read-only)"
    printf "Continue? [y/N] "
    read -r ans || true
    [[ "$ans" =~ ^[Yy] ]] || { echo "Aborted."; exit 0; }
  fi
}

dump_prod() {
  if $DRY_RUN; then
    echo "[dry-run] would dump public + auth.{users,identities} (data-only) from $PROD_SSH"
    echo "          leaving out: $(build_keep_dump_args "$SYNC_KEEP_TABLES")"
    return 0
  fi
  echo "==> Dumping public schema from prod (data-only)..."
  ssh "$PROD_SSH" "cd '$PROD_DIR' && docker compose exec -T db \
    pg_dump -U postgres -d postgres --data-only --no-owner --no-privileges \
    --schema=public $(build_keep_dump_args "$SYNC_KEEP_TABLES") 2>/dev/null" > "$WORKDIR/public.sql"
  dump_looks_like_sql "$WORKDIR/public.sql" || {
    echo "ERROR: public dump does not look like SQL (SSH/compose error?)" >&2; exit 1; }

  echo "==> Dumping auth.users + auth.identities from prod (data-only)..."
  ssh "$PROD_SSH" "cd '$PROD_DIR' && docker compose exec -T db \
    pg_dump -U postgres -d postgres --data-only --no-owner --no-privileges \
    --table=auth.users --table=auth.identities 2>/dev/null" > "$WORKDIR/auth.sql"
  dump_looks_like_sql "$WORKDIR/auth.sql" || {
    echo "ERROR: auth dump does not look like SQL (SSH/compose error?)" >&2; exit 1; }
}

fetch_images() {
  local img_dir
  if $DRY_RUN; then
    echo "[dry-run] would find product-images under $PROD_STORAGE_DIR and rsync it to $WORKDIR/product-images/"
    return 0
  fi
  echo "==> Locating product-images on prod..."
  img_dir="$(ssh "$PROD_SSH" "find '$PROD_STORAGE_DIR' -type d -name product-images | head -n1")"
  if [[ -z "$img_dir" ]]; then
    echo "WARN: no 'product-images' directory found under $PROD_STORAGE_DIR; skipping images." >&2
    return 0
  fi
  echo "==> Syncing images from $img_dir ..."
  mkdir -p "$WORKDIR/product-images"
  rsync -a -e ssh "$PROD_SSH:$img_dir/" "$WORKDIR/product-images/"
}

restore_db() {
  local public_tables truncate_stmt
  public_tables="$(docker exec "$DEV_DB_CONTAINER" psql -tA -U postgres -d postgres -c \
    "SELECT string_agg(format('%I.%I', schemaname, tablename), ', ') FROM pg_tables WHERE schemaname='public'")"
  [[ -n "$public_tables" ]] || { echo "ERROR: could not list public tables in dev" >&2; exit 1; }
  truncate_stmt="$(build_truncate_stmt "$public_tables")"

  if $DRY_RUN; then
    echo "[dry-run] would restore into $DEV_DB_CONTAINER inside one transaction:"
    echo "  BEGIN; SET session_replication_role = replica;"
    echo "  <copy kept tables [$SYNC_KEEP_TABLES] + companies [$SYNC_KEEP_COMPANY_COLUMNS] to temp tables>"
    echo "  $truncate_stmt"
    echo "  \\i auth.sql ; \\i public.sql"
    echo "  <put kept rows back, drop the ones whose user/company is gone, restore companies columns>"
    echo "  SET session_replication_role = default; COMMIT;"
    return 0
  fi

  echo "==> Restoring into dev (single transaction, triggers/FK off, kept tables preserved)..."
  build_restore_sql "$truncate_stmt" "$WORKDIR/auth.sql" "$WORKDIR/public.sql" \
      "$SYNC_KEEP_TABLES" "$SYNC_KEEP_COMPANY_COLUMNS" \
    | docker exec -i "$DEV_DB_CONTAINER" psql -v ON_ERROR_STOP=1 -U postgres -d postgres
}

upload_images() {
  local key namedir obj file mime code total=0 fails=0
  if $DRY_RUN; then
    echo "[dry-run] would upload each product-images object via POST $DEV_SUPABASE_URL/storage/v1/object/product-images/<name>"
    return 0
  fi
  [[ -d "$WORKDIR/product-images" ]] || { echo "No images to upload."; return 0; }

  # --workdir (not `cd`): see the note in preflight() re: the CLI's .env parser.
  key="$( supabase --workdir "$SUPABASE_PROJECT_DIR" status -o env \
          | sed -n 's/^SERVICE_ROLE_KEY="\(.*\)"$/\1/p' || true )"
  [[ -n "$key" ]] || { echo "ERROR: could not read SERVICE_ROLE_KEY from 'supabase status'" >&2; exit 1; }

  echo "==> Uploading product images to dev Storage API..."
  # process substitution (not a pipe) so the counters persist in this shell
  while IFS= read -r namedir; do
    obj="$(basename "$namedir")"
    file="$(ls -t "$namedir" 2>/dev/null | head -n1)"
    [[ -n "$file" ]] || continue
    file="$namedir/$file"
    mime="$(mime_for "$obj")"
    total=$((total+1))
    code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST \
      "$DEV_SUPABASE_URL/storage/v1/object/product-images/$obj" \
      -H "Authorization: Bearer $key" \
      -H "Content-Type: $mime" \
      -H "x-upsert: true" \
      --data-binary "@$file" || echo 000)"
    if [[ ! "$code" =~ ^2 ]]; then
      echo "WARN: upload failed (HTTP $code) for $obj" >&2
      fails=$((fails+1))
    fi
  done < <(find "$WORKDIR/product-images" -mindepth 1 -maxdepth 1 -type d)

  echo "Images uploaded: $((total - fails))/$total ($fails failed)."
}

verify_and_cleanup() {
  echo "==> Row counts in dev:"
  docker exec "$DEV_DB_CONTAINER" psql -U postgres -d postgres -c "
    SELECT 'auth.users'            AS entity, count(*) FROM auth.users
    UNION ALL SELECT 'companies',      count(*) FROM public.companies
    UNION ALL SELECT 'embeddeds',      count(*) FROM public.embeddeds
    UNION ALL SELECT 'vendingMachine', count(*) FROM public.\"vendingMachine\"
    UNION ALL SELECT 'products',       count(*) FROM public.products
    UNION ALL SELECT 'sales',          count(*) FROM public.sales
    UNION ALL SELECT 'storage(images)',count(*) FROM storage.objects WHERE bucket_id='product-images';"

  if [[ -d "$WORKDIR/product-images" ]]; then
    local local_imgs
    local_imgs="$(find "$WORKDIR/product-images" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
    echo "Local image objects fetched: $local_imgs (storage(images) below this = uploads skipped for size/mime)."
  fi

  if ! $KEEP_DUMPS; then rm -f "$WORKDIR/public.sql" "$WORKDIR/auth.sql"; fi
  if $CLEAN_CACHE; then rm -rf "$WORKDIR/product-images"; fi
}

# ---------- entry point ----------

usage() {
  cat <<'EOF'
Usage: scripts/sync-prod-to-dev.sh [options]

Refreshes the local Supabase CLI dev DB with production data
(clones prod auth.users/identities + all public data + product images).

Options:
  --yes          Skip the confirmation prompt (for unattended/cron runs)
  --dry-run      Preview; makes no writes (reads the dev DB catalog read-only to show the exact TRUNCATE)
  --skip-images  Refresh the DB only (no image fetch/upload)
  --keep-dumps   Keep tmp/sync/*.sql after the run
  --clean        Also delete the tmp/sync/product-images cache after the run
  -h, --help     Show this help

Config: scripts/sync-prod-to-dev.env (copy from .env.example). Requires a
running local stack (cd Docker && supabase start).
EOF
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes)         ASSUME_YES=true ;;
      --dry-run)     DRY_RUN=true ;;
      --skip-images) SKIP_IMAGES=true ;;
      --keep-dumps)  KEEP_DUMPS=true ;;
      --clean)       CLEAN_CACHE=true ;;
      -h|--help)     usage; exit 0 ;;
      *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
    esac
    shift
  done

  mkdir -p "$WORKDIR"
  preflight
  dump_prod
  $SKIP_IMAGES || fetch_images
  restore_db
  $SKIP_IMAGES || upload_images
  verify_and_cleanup
  echo ""
  echo "Done. Log into dev (http://localhost:3000) with your PRODUCTION credentials."
}

# Only run main when executed directly, not when sourced by tests.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
