-- Retention for the per-device logs that had none and grew forever:
-- mdb_log, device_restarts and dex_snapshots (which holds the raw audit bytes).
--
-- Per device, the newest row older than the cut-off is kept. It is the starting
-- point for the period that remains: the MDB state at its beginning, and the
-- "start" snapshot dex_reconcile_gaps needs to cover the full period.

CREATE OR REPLACE FUNCTION public.prune_device_logs(p_keep interval DEFAULT interval '90 days')
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_cutoff   timestamptz := now() - p_keep;
  v_mdb      bigint;
  v_restarts bigint;
  v_dex      bigint;
BEGIN
  IF p_keep IS NULL OR p_keep < interval '1 day' THEN
    RAISE EXCEPTION 'p_keep must be at least 1 day';
  END IF;

  DELETE FROM public.mdb_log l
  USING (SELECT embedded_id, max(created_at) AS keep_from
           FROM public.mdb_log WHERE created_at < v_cutoff GROUP BY embedded_id) k
  WHERE l.embedded_id = k.embedded_id AND l.created_at < k.keep_from;
  GET DIAGNOSTICS v_mdb = ROW_COUNT;

  DELETE FROM public.device_restarts r
  USING (SELECT embedded_id, max(created_at) AS keep_from
           FROM public.device_restarts WHERE created_at < v_cutoff GROUP BY embedded_id) k
  WHERE r.embedded_id = k.embedded_id AND r.created_at < k.keep_from;
  GET DIAGNOSTICS v_restarts = ROW_COUNT;

  DELETE FROM public.dex_snapshots d
  USING (SELECT embedded_id, max(captured_at) AS keep_from
           FROM public.dex_snapshots WHERE captured_at < v_cutoff GROUP BY embedded_id) k
  WHERE d.embedded_id = k.embedded_id AND d.captured_at < k.keep_from;
  GET DIAGNOSTICS v_dex = ROW_COUNT;

  RETURN jsonb_build_object('mdb_log', v_mdb, 'device_restarts', v_restarts, 'dex_snapshots', v_dex);
END;
$$;

COMMENT ON FUNCTION public.prune_device_logs(interval) IS
  'Called daily by pg_cron. Deletes mdb_log, device_restarts and dex_snapshots rows older than p_keep (default 90 days), keeping the newest older row per device. Returns the deleted counts.';

REVOKE ALL ON FUNCTION public.prune_device_logs(interval) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.prune_device_logs(interval) FROM anon, authenticated;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
        IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'prune_device_logs') THEN
            PERFORM cron.unschedule('prune_device_logs');
        END IF;

        PERFORM cron.schedule(
            'prune_device_logs',
            '30 3 * * *',
            $cron$SELECT public.prune_device_logs();$cron$
        );
    ELSE
        RAISE WARNING 'pg_cron not installed; prune_device_logs not scheduled. Invoke prune_device_logs() manually or fix shared_preload_libraries.';
    END IF;
END $$;
