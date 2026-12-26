-- companies: no client role selects the Stripe / Anthropic secrets, admins can
-- still set, remove and read them (masked hint, full key on request), everything else of the row
-- stays readable. Rolled back. Plain ASSERTs, real role switches.
BEGIN;

INSERT INTO public.companies (id, name, stripe_secret_key, stripe_publishable_key, stripe_webhook_secret, anthropic_api_key) VALUES
  ('c0000000-0000-0000-0000-00000000000a', 'Secret Co', 'stripe-secret-AAAAAAAAAAAA1111',
   'pk_test_BBBBBBBBBBBBBBBBBBBB2222', 'whsec_short', NULL),
  ('c0000000-0000-0000-0000-00000000000b', 'Other Co', 'stripe-secret-ZZZZZZZZZZZZ9999', NULL, NULL, NULL);
INSERT INTO auth.users (id, instance_id, email, created_at) VALUES
  ('c1000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000000', 'secret-admin@test.local', now()),
  ('c1000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-000000000000', 'secret-viewer@test.local', now());
INSERT INTO public.organization_members (company_id, user_id, role) VALUES
  ('c0000000-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a', 'admin'),
  ('c0000000-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000b', 'viewer');

-- Every other column must be granted: catches a new column whose migration
-- forgot the GRANT.
DO $$
DECLARE v_missing text;
BEGIN
  SELECT string_agg(attname, ', ') INTO v_missing FROM pg_attribute
   WHERE attrelid = 'public.companies'::regclass AND attnum > 0 AND NOT attisdropped
     AND attname NOT IN ('stripe_secret_key', 'stripe_webhook_secret', 'anthropic_api_key')
     AND NOT has_column_privilege('authenticated', 'public.companies', attname, 'SELECT');
  ASSERT v_missing IS NULL, 'columns without a SELECT grant: ' || v_missing;
END $$;

-- ─── Viewer and admin: secrets are not readable in any way ─────────────────
CREATE FUNCTION pg_temp.assert_denied(p_sql text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN insufficient_privilege THEN RETURN;
  END;
  RAISE EXCEPTION 'not denied: %', p_sql;
END $$;

DO $$
DECLARE v_user text; v_col text;
BEGIN
  FOREACH v_user IN ARRAY ARRAY['c1000000-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000b'] LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
    SET LOCAL ROLE authenticated;
    ASSERT (SELECT name FROM public.companies) = 'Secret Co', 'own row stays readable, only the own one';
    PERFORM pg_temp.assert_denied('SELECT * FROM public.companies');
    FOREACH v_col IN ARRAY ARRAY['stripe_secret_key', 'stripe_webhook_secret', 'anthropic_api_key'] LOOP
      PERFORM pg_temp.assert_denied(format('SELECT %I FROM public.companies', v_col));
      PERFORM pg_temp.assert_denied(format('SELECT id FROM public.companies WHERE %I LIKE ''s%%''', v_col));
      PERFORM pg_temp.assert_denied(format('UPDATE public.companies SET name = name RETURNING %I', v_col));
    END LOOP;
    PERFORM pg_temp.assert_denied($q$SELECT public.mask_secret('x')$q$);
    RESET ROLE;
  END LOOP;
END $$;

-- ─── Viewer: no hint, no change ────────────────────────────────────────────
DO $$
DECLARE v_n int;
BEGIN
  PERFORM set_config('request.jwt.claims', '{"sub":"c1000000-0000-0000-0000-00000000000b","role":"authenticated"}', true);
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.assert_denied('SELECT public.get_company_key_status()');
  PERFORM pg_temp.assert_denied($q$SELECT public.get_company_key('stripe_secret_key')$q$);
  UPDATE public.companies SET anthropic_api_key = 'x' WHERE id = 'c0000000-0000-0000-0000-00000000000a';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  ASSERT v_n = 0, 'a viewer changes nothing';
  RESET ROLE;
END $$;

-- ─── Admin: masked hint, set and remove ────────────────────────────────────
DO $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', '{"sub":"c1000000-0000-0000-0000-00000000000a","role":"authenticated"}', true);
  SET LOCAL ROLE authenticated;
  v := public.get_company_key_status();
  ASSERT v->>'stripe_secret_key' = 'stripe-sec...1111', v::text;
  ASSERT v->>'stripe_publishable_key' = 'pk_test_BB...2222', v::text;
  ASSERT v->>'stripe_webhook_secret' = '...', 'a short value shows nothing of itself';
  ASSERT v->>'anthropic_api_key' IS NULL, 'not set';
  ASSERT public.get_company_key('stripe_secret_key') = 'stripe-secret-AAAAAAAAAAAA1111', 'full key of the own company';
  ASSERT public.get_company_key('stripe_webhook_secret') = 'whsec_short', 'each name gives its own key';
  ASSERT public.get_company_key('anthropic_api_key') IS NULL, 'not set';
  BEGIN
    PERFORM public.get_company_key('name');
    RAISE EXCEPTION 'other columns must be refused' USING errcode = 'P0001';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  UPDATE public.companies SET anthropic_api_key = 'sk-ant-api-CCCCCCCCCCCCCCCC3333', stripe_secret_key = NULL
   WHERE id = 'c0000000-0000-0000-0000-00000000000a';
  v := public.get_company_key_status();
  ASSERT v->>'anthropic_api_key' = 'sk-ant-api...3333' AND v->>'stripe_secret_key' IS NULL, v::text;
  RESET ROLE;
END $$;

-- ─── Not signed in / service role ──────────────────────────────────────────
DO $$
BEGIN
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  SET LOCAL ROLE anon;
  PERFORM pg_temp.assert_denied('SELECT id FROM public.companies');
  PERFORM pg_temp.assert_denied('SELECT public.get_company_key_status()');
  PERFORM pg_temp.assert_denied($q$SELECT public.get_company_key('stripe_secret_key')$q$);
  RESET ROLE;
  SET LOCAL ROLE service_role;
  ASSERT (SELECT anthropic_api_key FROM public.companies WHERE id = 'c0000000-0000-0000-0000-00000000000a')
         = 'sk-ant-api-CCCCCCCCCCCCCCCC3333', 'the edge functions still read the key';
  RESET ROLE;
END $$;

ROLLBACK;
