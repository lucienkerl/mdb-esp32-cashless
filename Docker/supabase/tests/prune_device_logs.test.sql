-- prune_device_logs: drops device log rows older than the retention, keeps the
-- newest older row per device, and is out of reach for app users.
-- Rolled back. Plain ASSERTs.
BEGIN;

DO $$
DECLARE
  v_company uuid := gen_random_uuid();
  v_busy    uuid := gen_random_uuid();
  v_quiet   uuid := gen_random_uuid();
  v_table   text;
  v_col     text;
  v_ages    int[];
  v_gap     bigint;
  v_raised  boolean := false;
BEGIN
  INSERT INTO public.companies (id, name) VALUES (v_company, 'Prune Co');
  INSERT INTO public.embeddeds (id, company) VALUES (v_busy, v_company), (v_quiet, v_company);

  -- busy: old and recent rows; quiet: only one row, older than the retention
  INSERT INTO public.mdb_log (embedded_id, state, created_at)
    SELECT v_busy, 'ENABLED', now() - make_interval(days => d) FROM unnest(ARRAY[200, 120, 95, 89, 1]) d;
  INSERT INTO public.mdb_log (embedded_id, state, created_at) VALUES (v_quiet, 'ENABLED', now() - interval '300 days');
  INSERT INTO public.device_restarts (embedded_id, reason, created_at)
    SELECT v_busy, 'ota', now() - make_interval(days => d) FROM unnest(ARRAY[200, 120, 95, 89, 1]) d;
  INSERT INTO public.device_restarts (embedded_id, reason, created_at) VALUES (v_quiet, 'ota', now() - interval '300 days');
  INSERT INTO public.dex_snapshots (embedded_id, slot_counters, captured_at)
    SELECT v_busy, jsonb_build_object('1', jsonb_build_object('vends', 1000 - d)), now() - make_interval(days => d)
    FROM unnest(ARRAY[200, 120, 95, 89, 1]) d;
  INSERT INTO public.dex_snapshots (embedded_id, captured_at) VALUES (v_quiet, now() - interval '300 days');

  PERFORM public.prune_device_logs();

  FOR v_table, v_col IN VALUES ('mdb_log', 'created_at'), ('device_restarts', 'created_at'), ('dex_snapshots', 'captured_at') LOOP
    EXECUTE format('SELECT array_agg(extract(day FROM now() - %I)::int ORDER BY %I) FROM public.%I WHERE embedded_id = $1', v_col, v_col, v_table)
      INTO v_ages USING v_busy;
    ASSERT v_ages = ARRAY[95, 89, 1], format('%s: expected 95,89,1 days, got %s', v_table, v_ages);
    EXECUTE format('SELECT array_agg(extract(day FROM now() - %I)::int) FROM public.%I WHERE embedded_id = $1', v_col, v_table)
      INTO v_ages USING v_quiet;
    ASSERT v_ages = ARRAY[300], format('%s: the only row of a quiet device must stay, got %s', v_table, v_ages);
  END LOOP;

  -- The kept snapshot is what lets a reconciliation cover the whole 90 days.
  SELECT gap INTO v_gap FROM public.dex_reconcile_gaps(v_busy, now() - interval '90 days', now()) WHERE item_number = 1;
  ASSERT v_gap = 94, 'reconciliation over 90 days must still find its start snapshot, got ' || coalesce(v_gap::text, 'null');

  -- A second run finds nothing left to delete for these devices
  PERFORM public.prune_device_logs();
  ASSERT (SELECT count(*) FROM public.mdb_log WHERE embedded_id = v_busy) = 3, 'second run must not delete more';

  BEGIN
    PERFORM public.prune_device_logs(interval '0');
  EXCEPTION WHEN raise_exception THEN v_raised := true;
  END;
  ASSERT v_raised, 'a retention under one day must be refused';

  ASSERT NOT has_function_privilege('authenticated', 'public.prune_device_logs(interval)', 'EXECUTE'), 'authenticated must not run it';
  ASSERT NOT has_function_privilege('anon', 'public.prune_device_logs(interval)', 'EXECUTE'), 'anon must not run it';
END $$;

ROLLBACK;
