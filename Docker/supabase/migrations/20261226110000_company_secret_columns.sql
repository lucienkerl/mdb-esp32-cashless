-- companies_select lets every member read their company's row, and the grant
-- covered the whole row: a viewer could read the Stripe secret key, the Stripe
-- webhook secret and the Anthropic key through the REST API.
--
-- No client role may read these three columns any more. Admins can still set and
-- remove them, see a masked hint through get_company_key_status() and read one
-- full key at a time through get_company_key(). The edge functions use the service role and are
-- not affected.
--
-- From here on SELECT on companies is granted per column. A migration that adds
-- a column clients need must also run:
--   GRANT SELECT (<column>) ON public.companies TO authenticated;
BEGIN;

REVOKE SELECT ON public.companies FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
  v_cols text;
BEGIN
  SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) INTO v_cols
    FROM pg_attribute
   WHERE attrelid = 'public.companies'::regclass
     AND attnum > 0 AND NOT attisdropped
     AND attname NOT IN ('stripe_secret_key', 'stripe_webhook_secret', 'anthropic_api_key');
  EXECUTE format('GRANT SELECT (%s) ON public.companies TO authenticated', v_cols);
END $$;

COMMENT ON COLUMN public.companies.stripe_secret_key     IS 'Secret: not readable by clients, admins use get_company_key()';
COMMENT ON COLUMN public.companies.stripe_webhook_secret IS 'Secret: not readable by clients, admins use get_company_key()';
COMMENT ON COLUMN public.companies.anthropic_api_key     IS 'Secret: not readable by clients, admins use get_company_key()';

-- First 10 and last 4 characters, enough to tell which key is stored. A value
-- too short for that shows nothing of itself.
CREATE OR REPLACE FUNCTION public.mask_secret(p_value text)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN coalesce(p_value, '') = '' THEN NULL
    WHEN length(p_value) < 24 THEN '...'
    ELSE left(p_value, 10) || '...' || right(p_value, 4)
  END
$$;

-- Masked keys of the caller's company, NULL for a key that is not set.
CREATE OR REPLACE FUNCTION public.get_company_key_status()
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF public.i_am_admin() IS NOT TRUE THEN
    RAISE EXCEPTION 'not authorized' USING errcode = '42501';
  END IF;
  RETURN (
    SELECT jsonb_build_object(
      'anthropic_api_key',      public.mask_secret(c.anthropic_api_key),
      'stripe_secret_key',      public.mask_secret(c.stripe_secret_key),
      'stripe_publishable_key', public.mask_secret(c.stripe_publishable_key),
      'stripe_webhook_secret',  public.mask_secret(c.stripe_webhook_secret))
      FROM public.companies c
     WHERE c.id = public.my_company_id()
  );
END $$;

-- One full key of the caller's company, for the "show" button in Settings.
CREATE OR REPLACE FUNCTION public.get_company_key(p_name text)
RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF public.i_am_admin() IS NOT TRUE THEN
    RAISE EXCEPTION 'not authorized' USING errcode = '42501';
  END IF;
  IF p_name IS NULL OR p_name NOT IN ('anthropic_api_key', 'stripe_secret_key',
                                      'stripe_publishable_key', 'stripe_webhook_secret') THEN
    RAISE EXCEPTION 'unknown key' USING errcode = '22023';
  END IF;
  RETURN (
    SELECT CASE p_name
      WHEN 'anthropic_api_key'      THEN c.anthropic_api_key
      WHEN 'stripe_secret_key'      THEN c.stripe_secret_key
      WHEN 'stripe_publishable_key' THEN c.stripe_publishable_key
      WHEN 'stripe_webhook_secret'  THEN c.stripe_webhook_secret
    END
      FROM public.companies c
     WHERE c.id = public.my_company_id()
  );
END $$;

REVOKE ALL ON FUNCTION public.get_company_key(text)     FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_company_key(text) TO authenticated;
REVOKE ALL ON FUNCTION public.mask_secret(text)         FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_company_key_status()  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_company_key_status() TO authenticated;

-- Do not report success if a leftover grant still exposes a key.
DO $$
DECLARE
  v_role text;
  v_col  text;
BEGIN
  FOREACH v_role IN ARRAY ARRAY['anon', 'authenticated'] LOOP
    FOREACH v_col IN ARRAY ARRAY['stripe_secret_key', 'stripe_webhook_secret', 'anthropic_api_key'] LOOP
      IF has_column_privilege(v_role, 'public.companies', v_col, 'SELECT') THEN
        RAISE EXCEPTION '% can still read companies.%', v_role, v_col;
      END IF;
    END LOOP;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';

COMMIT;
