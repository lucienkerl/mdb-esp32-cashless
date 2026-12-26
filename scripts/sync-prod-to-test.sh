#!/usr/bin/env bash
# sync-prod-to-test.sh — refresh the TEST server's DB + product images with production data.
# Runs ON the test box. Pulls prod read-only over SSH; all destructive work is LOCAL.
# Design: docs/superpowers/specs/2026-06-08-prod-to-test-data-sync-design.md
# Portable to macOS/Linux bash 3.2 — no bash-4-only features.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TEST_DIR="$REPO_ROOT/Docker"                 # this box's compose dir (restore target)
TEST_ENV="$TEST_DIR/.env"                    # the full Supabase env file on this box
ENV_FILE="$SCRIPT_DIR/sync-prod-to-test.env" # operator config (PROD_SSH, expected domain)
WORKDIR="$REPO_ROOT/tmp/sync-test"

# Flag defaults
ASSUME_YES=false
CLEAN_CACHE=false
KEEP_DUMPS=false
SKIP_IMAGES=false
DRY_RUN=false

# What the test server keeps of its own across a sync. The sync is about the
# business data (products, machines, sales, stock); the test server's own
# devices, integrations and secrets must survive it, and prod's must never
# reach the test server (its push tokens would send test pushes to live apps,
# its live Stripe keys would take real payments). Both lists can be replaced
# in sync-prod-to-test.env.
#   SYNC_KEEP_TABLES: public tables whose rows stay as they are on test and are
#     not copied from prod. Names, '%' as the only wildcard. A name that matches
#     no table is fine (the WhatsApp tables only exist on some branches).
#   SYNC_KEEP_COMPANY_COLUMNS: companies columns that keep the test value; a
#     company that only exists on prod gets NULL there, never prod's value.
SYNC_KEEP_TABLES_DEFAULT="push_subscriptions notification_settings notification_preferences api_keys provider_settings whatsapp_%"
SYNC_KEEP_COMPANY_COLUMNS_DEFAULT="stripe_secret_key stripe_publishable_key stripe_webhook_secret anthropic_api_key"
SYNC_KEEP_TABLES="${SYNC_KEEP_TABLES:-}"
SYNC_KEEP_COMPANY_COLUMNS="${SYNC_KEEP_COMPANY_COLUMNS:-}"

# Resolved in preflight()
TEST_PUBLIC_URL=""
TEST_SERVICE_KEY=""
TEST_SUPABASE_URL=""
PROD_PUBLIC_URL=""

# ---------- pure helpers (unit-tested in scripts/test/test-sync-test-helpers.sh) ----------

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

read_env_value() {
  # $1 = path to a .env file, $2 = key. Echoes the value (surrounding quotes +
  # trailing CR stripped). Returns 1 if the file or key is absent / value empty.
  # Uses grep|cut, NEVER `source`: the full Supabase .env ships unquoted values
  # with spaces (STUDIO_DEFAULT_ORGANIZATION=Default Organization) and multi-line
  # PEM blocks (APNS_PRIVATE_KEY) that `source` mis-parses. cut -f2- keeps any
  # '=' in the value (e.g. a JWT's trailing '==' padding). See Docker/update.sh.
  local file="$1" key="$2" val
  [[ -f "$file" ]] || return 1
  val="$(grep -E "^[[:space:]]*${key}=" "$file" 2>/dev/null | head -n1 | cut -d= -f2-)"
  [[ -n "$val" ]] || return 1
  val="${val%$'\r'}"                  # strip trailing CR (CRLF files)
  val="${val#\"}"; val="${val%\"}"    # strip surrounding double quotes
  val="${val#\'}"; val="${val%\'}"    # strip surrounding single quotes
  printf '%s' "$val"
}

domain_in_url() {
  # $1 = url, $2 = expected domain substring. rc 0 if present, 1 otherwise.
  # Guard A's decision: the test box's SUPABASE_PUBLIC_URL must contain the
  # operator-configured test domain. Substring containment is by design.
  local url="$1" domain="$2"
  [[ -n "$domain" ]] || return 1
  [[ "$url" == *"$domain"* ]]
}

migrations_compare() {
  # $1 = prod migration names, $2 = test migration names (newline-separated).
  # Guard C's decision. rc 0: identical. rc 2: test has every prod migration
  # plus newer ones (a feature branch on the test server) — echoes the extra
  # names; the data-only restore fills their new columns with defaults and
  # leaves their new tables to the keep list. rc 1: prod has migrations test
  # lacks — echoes them; prod's dump would not fit the older test schema.
  local missing extra
  missing="$(LC_ALL=C comm -23 <(printf '%s\n' "$1" | sed '/^$/d' | LC_ALL=C sort -u) \
                               <(printf '%s\n' "$2" | sed '/^$/d' | LC_ALL=C sort -u))"
  extra="$(LC_ALL=C comm -13 <(printf '%s\n' "$1" | sed '/^$/d' | LC_ALL=C sort -u) \
                             <(printf '%s\n' "$2" | sed '/^$/d' | LC_ALL=C sort -u))"
  if [[ -n "$missing" ]]; then printf '%s\n' "$missing"; return 1; fi
  if [[ -n "$extra" ]];   then printf '%s\n' "$extra";   return 2; fi
  return 0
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
    RAISE NOTICE 'sync: kept test rows of %: %', r.tbl, r.n;
  END LOOP;
  RAISE NOTICE 'sync: kept rows dropped or unlinked (their user/company/machine is gone): %', v_dropped;
  RAISE NOTICE 'sync: companies columns kept from test: %', coalesce(nullif(v_cols, ''), '(none)');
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
  for tool in docker ssh rsync curl; do
    command -v "$tool" >/dev/null 2>&1 \
      || { echo "ERROR: required tool not found on PATH: $tool" >&2; exit 1; }
  done

  [[ -f "$ENV_FILE" ]] || {
    echo "ERROR: config not found: $ENV_FILE" >&2
    echo "       Copy scripts/sync-prod-to-test.env.example and fill it in." >&2
    exit 1; }
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  : "${PROD_SSH:?set PROD_SSH in $ENV_FILE}"
  : "${PROD_DIR:?set PROD_DIR in $ENV_FILE}"
  : "${PROD_STORAGE_DIR:?set PROD_STORAGE_DIR in $ENV_FILE}"
  : "${TEST_EXPECTED_DOMAIN:?set TEST_EXPECTED_DOMAIN in $ENV_FILE}"
  [[ -n "$SYNC_KEEP_TABLES" ]]          || SYNC_KEEP_TABLES="$SYNC_KEEP_TABLES_DEFAULT"
  [[ -n "$SYNC_KEEP_COMPANY_COLUMNS" ]] || SYNC_KEEP_COMPANY_COLUMNS="$SYNC_KEEP_COMPANY_COLUMNS_DEFAULT"
  valid_keep_list "$SYNC_KEEP_TABLES" && valid_keep_list "$SYNC_KEEP_COMPANY_COLUMNS" || {
    echo "ERROR: SYNC_KEEP_TABLES / SYNC_KEEP_COMPANY_COLUMNS may only hold lowercase names (and '%')." >&2
    exit 1; }

  [[ -f "$TEST_ENV" ]] || { echo "ERROR: test stack env not found: $TEST_ENV" >&2; exit 1; }
  [[ -f "$TEST_DIR/docker-compose.yml" ]] || { echo "ERROR: $TEST_DIR is not a compose dir (no docker-compose.yml)" >&2; exit 1; }

  # Read this box's identity from its own Docker/.env (grep|cut, never source).
  TEST_PUBLIC_URL="$(read_env_value "$TEST_ENV" SUPABASE_PUBLIC_URL || true)"
  TEST_SERVICE_KEY="$(read_env_value "$TEST_ENV" SERVICE_ROLE_KEY || true)"
  local kong_port; kong_port="$(read_env_value "$TEST_ENV" KONG_HTTP_PORT || true)"
  [[ -n "$kong_port" ]] || kong_port=8000
  TEST_SUPABASE_URL="http://localhost:${kong_port}"
  [[ -n "$TEST_PUBLIC_URL" ]]  || { echo "ERROR: SUPABASE_PUBLIC_URL missing from $TEST_ENV" >&2; exit 1; }
  [[ -n "$TEST_SERVICE_KEY" ]] || { echo "ERROR: SERVICE_ROLE_KEY missing from $TEST_ENV" >&2; exit 1; }

  # --- Guard A: this box self-identifies as test ---
  domain_in_url "$TEST_PUBLIC_URL" "$TEST_EXPECTED_DOMAIN" || {
    echo "ERROR: safety guard A failed." >&2
    echo "  This box's SUPABASE_PUBLIC_URL ($TEST_PUBLIC_URL)" >&2
    echo "  does not contain TEST_EXPECTED_DOMAIN ($TEST_EXPECTED_DOMAIN)." >&2
    echo "  Refusing — this may be the PROD box or a misconfiguration." >&2
    exit 1; }

  # --- Connectivity: local test DB must be up before we probe further ---
  ( cd "$TEST_DIR" && docker compose exec -T db pg_isready -U postgres ) >/dev/null 2>&1 || {
    echo "ERROR: test DB not accepting connections (cd $TEST_DIR && docker compose exec db pg_isready)" >&2
    echo "       Start the test stack first: (cd $TEST_DIR && docker compose up -d)" >&2
    exit 1; }

  # --- Guard B: source != target (read prod's public URL over SSH) ---
  # `|| true` so an SSH/read failure falls through to the diagnostic below instead
  # of aborting mid-substitution under `set -e`/`pipefail`. Strip CR + surrounding
  # quotes the same way read_env_value does, so prod and test are compared symmetrically.
  PROD_PUBLIC_URL="$(ssh "$PROD_SSH" "grep -E '^[[:space:]]*SUPABASE_PUBLIC_URL=' '$PROD_DIR/.env' | head -n1 | cut -d= -f2-" 2>/dev/null | tr -d '\r' || true)"
  PROD_PUBLIC_URL="${PROD_PUBLIC_URL#\"}"; PROD_PUBLIC_URL="${PROD_PUBLIC_URL%\"}"
  PROD_PUBLIC_URL="${PROD_PUBLIC_URL#\'}"; PROD_PUBLIC_URL="${PROD_PUBLIC_URL%\'}"
  [[ -n "$PROD_PUBLIC_URL" ]] || {
    echo "ERROR: could not read prod SUPABASE_PUBLIC_URL over SSH ($PROD_SSH : $PROD_DIR/.env)" >&2
    echo "       Check PROD_SSH / PROD_DIR and that this box can SSH to prod." >&2
    exit 1; }
  [[ "$PROD_PUBLIC_URL" != "$TEST_PUBLIC_URL" ]] || {
    echo "ERROR: safety guard B failed — prod and test SUPABASE_PUBLIC_URL are identical:" >&2
    echo "  $TEST_PUBLIC_URL" >&2
    echo "  Source and target must differ. Refusing." >&2
    exit 1; }

  # --- Guard C: migration state (names in public._migrations) ---
  # Test may be AHEAD of prod (it runs feature branches); prod must not be ahead
  # of test. `|| true` so a read failure falls through to the explicit check.
  local prod_migs test_migs prod_rc test_rc diff_names guard_rc
  prod_migs="$(ssh "$PROD_SSH" "cd '$PROD_DIR' && docker compose exec -T db psql -tA -U postgres -d postgres -c 'SELECT name FROM public._migrations ORDER BY name'" 2>/dev/null | tr -d '\r')" && prod_rc=0 || prod_rc=$?
  test_migs="$( ( cd "$TEST_DIR" && docker compose exec -T db psql -tA -U postgres -d postgres -c 'SELECT name FROM public._migrations ORDER BY name' ) 2>/dev/null | tr -d '\r')" && test_rc=0 || test_rc=$?
  [[ "$prod_rc" -eq 0 && "$test_rc" -eq 0 && -n "$prod_migs" && -n "$test_migs" ]] || {
    echo "ERROR: could not read public._migrations from prod and/or test (SSH/compose error?)." >&2
    exit 1; }
  diff_names="$(migrations_compare "$prod_migs" "$test_migs")" && guard_rc=0 || guard_rc=$?
  if [[ "$guard_rc" -eq 1 ]]; then
    echo "ERROR: safety guard C failed — prod has migrations the test server lacks:" >&2
    printf '  %s\n' $diff_names >&2
    echo "  Deploy the test server to at least prod's version first, then re-run." >&2
    exit 1
  fi
  if [[ "$guard_rc" -eq 2 ]]; then
    echo "NOTE: the test server has migrations prod does not have yet:"
    printf '  %s\n' $diff_names
    echo "  Their new columns get their defaults; data a migration wrote into existing"
    echo "  tables is replaced by prod's. New tables stay empty unless they are kept."
  fi

  echo "    kept from test: tables [$SYNC_KEEP_TABLES], companies columns [$SYNC_KEEP_COMPANY_COLUMNS]"
  echo "==> Guards passed."
  echo "    source (read-only): $PROD_SSH   $PROD_PUBLIC_URL"
  echo "    target (this box) : $TEST_DIR   $TEST_PUBLIC_URL"

  if ! $ASSUME_YES && ! $DRY_RUN; then
    echo ""
    echo "This will REPLACE the TEST database's data with production data,"
    echo "except the kept tables and companies columns listed above."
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
  public_tables="$( ( cd "$TEST_DIR" && docker compose exec -T db psql -tA -U postgres -d postgres -c \
    "SELECT string_agg(format('%I.%I', schemaname, tablename), ', ') FROM pg_tables WHERE schemaname='public'" ) 2>/dev/null | tr -d '\r' || true )"
  [[ -n "$public_tables" ]] || { echo "ERROR: could not list public tables in the test DB (is the test stack up?)" >&2; exit 1; }
  truncate_stmt="$(build_truncate_stmt "$public_tables")"

  if $DRY_RUN; then
    echo "[dry-run] would restore into the TEST db inside one transaction:"
    echo "  BEGIN; SET session_replication_role = replica;"
    echo "  <copy kept tables [$SYNC_KEEP_TABLES] + companies [$SYNC_KEEP_COMPANY_COLUMNS] to temp tables>"
    echo "  $truncate_stmt"
    echo "  <auth.sql> ; <public.sql>"
    echo "  <put kept rows back, drop the ones whose user/company is gone, restore companies columns>"
    echo "  SET session_replication_role = default; COMMIT;"
    return 0
  fi

  echo "==> Restoring into test (single transaction, triggers/FK off, kept tables preserved)..."
  build_restore_sql "$truncate_stmt" "$WORKDIR/auth.sql" "$WORKDIR/public.sql" \
      "$SYNC_KEEP_TABLES" "$SYNC_KEEP_COMPANY_COLUMNS" \
    | ( cd "$TEST_DIR" && docker compose exec -T db psql -v ON_ERROR_STOP=1 -U postgres -d postgres )
}

upload_images() {
  local namedir obj file mime code total=0 fails=0
  if $DRY_RUN; then
    echo "[dry-run] would upload each product-images object via POST $TEST_SUPABASE_URL/storage/v1/object/product-images/<name>"
    return 0
  fi
  [[ -d "$WORKDIR/product-images" ]] || { echo "No images to upload."; return 0; }

  echo "==> Uploading product images to the test Storage API ($TEST_SUPABASE_URL)..."
  # process substitution (not a pipe) so the counters persist in this shell
  while IFS= read -r namedir; do
    obj="$(basename "$namedir")"
    file="$(ls -t "$namedir" 2>/dev/null | head -n1)"
    [[ -n "$file" ]] || continue
    file="$namedir/$file"
    mime="$(mime_for "$obj")"
    total=$((total+1))
    code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST \
      "$TEST_SUPABASE_URL/storage/v1/object/product-images/$obj" \
      -H "Authorization: Bearer $TEST_SERVICE_KEY" \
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
  echo "==> Row counts in test:"
  ( cd "$TEST_DIR" && docker compose exec -T db psql -U postgres -d postgres -c "
    SELECT 'auth.users'            AS entity, count(*) FROM auth.users
    UNION ALL SELECT 'companies',      count(*) FROM public.companies
    UNION ALL SELECT 'embeddeds',      count(*) FROM public.embeddeds
    UNION ALL SELECT 'vendingMachine', count(*) FROM public.\"vendingMachine\"
    UNION ALL SELECT 'products',       count(*) FROM public.products
    UNION ALL SELECT 'sales',          count(*) FROM public.sales
    UNION ALL SELECT 'storage(images)',count(*) FROM storage.objects WHERE bucket_id='product-images';" )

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
Usage: scripts/sync-prod-to-test.sh [options]

Refreshes the TEST server's database + product images with PRODUCTION data.
Run this ON THE TEST BOX. Prod is read-only; all destructive work is local.

Options:
  --yes          Skip the confirmation prompt (for unattended/cron runs)
  --dry-run      Run the read-only safety guards and print planned actions; makes no writes
  --skip-images  Refresh the DB only (no image fetch/upload)
  --keep-dumps   Keep tmp/sync-test/*.sql after the run
  --clean        Also delete the tmp/sync-test/product-images cache after the run
  -h, --help     Show this help

Config: scripts/sync-prod-to-test.env (copy from .env.example).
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
  echo "Done. Log into the test frontend ($TEST_PUBLIC_URL) with your production credentials."
}

# Only run main when executed directly, not when sourced by tests.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
