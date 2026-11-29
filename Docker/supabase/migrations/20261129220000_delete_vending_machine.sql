-- Delete a vending machine (web, iOS, Android: Machine settings → "Delete machine").
--
-- Until now a machine could only be removed in Supabase Studio. Deleting the
-- row was already mostly safe (every per-machine table cascades, sales and
-- cash book entries are SET NULL, the offerings trigger skips removals of a
-- machine that is going away), so this migration only closes the gaps and
-- gives the clients one admin-only, logged entry point:
--
-- * The device is not deleted. The link lives on vendingMachine.embedded, so
--   it goes with the row: the device shows up as unassigned under Devices and
--   can be put into another machine.
-- * Sales reported by a device stay. They keep their embedded_id, so company
--   totals, reports and the cash book do not change; only the machine
--   reference is cleared. The same goes for paxcounter rows.
-- * Sales without a device (entered by hand or imported from Nayax) are
--   deleted with the machine: once machine_id is cleared nothing ties them to
--   the company any more (sales RLS goes through embedded_id or machine_id),
--   so they would stay in the table invisible to everyone.
-- * Stripe payments are an audit trail of money that was actually charged.
--   They used to cascade away with the machine; now they keep the row and
--   lose only the machine reference.
-- * Everything else that only makes sense for this machine goes with it:
--   slots and their stock, slot change requests, tour notes, posters,
--   insights, customer feedback, wishes, restock subscriptions and the
--   offering history.
-- * One activity_log entry (`machine_deleted`) records who deleted what.

-- ── Stripe payments: keep them, drop the machine reference ───────────────
ALTER TABLE public.payments ALTER COLUMN machine_id DROP NOT NULL;
ALTER TABLE public.payments DROP CONSTRAINT IF EXISTS payments_machine_id_fkey;
ALTER TABLE public.payments
  ADD CONSTRAINT payments_machine_id_fkey
  FOREIGN KEY (machine_id) REFERENCES public."vendingMachine"(id) ON DELETE SET NULL;

-- ── delete_vending_machine ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.delete_vending_machine(p_machine_id uuid)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE
  v_machine      public."vendingMachine"%ROWTYPE;
  v_sales_kept   integer;
  v_manual_sales integer;
  v_trays        integer;
BEGIN
  SELECT * INTO v_machine
    FROM public."vendingMachine"
   WHERE id = p_machine_id
     AND company = public.my_company_id()
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'machine not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT public.i_am_admin() THEN
    RAISE EXCEPTION 'only admins can delete machines' USING ERRCODE = '42501';
  END IF;

  SELECT count(*) INTO v_trays FROM public.machine_trays WHERE machine_id = p_machine_id;
  SELECT count(*) INTO v_sales_kept
    FROM public.sales WHERE machine_id = p_machine_id AND embedded_id IS NOT NULL;

  WITH gone AS (
    DELETE FROM public.sales
     WHERE machine_id = p_machine_id AND embedded_id IS NULL
    RETURNING 1
  )
  SELECT count(*) INTO v_manual_sales FROM gone;

  INSERT INTO public.activity_log (company_id, user_id, entity_type, entity_id, action, metadata)
  VALUES (
    v_machine.company, auth.uid(), 'machine', p_machine_id::text, 'machine_deleted',
    jsonb_build_object(
      'machine_name', v_machine.name,
      'device_id', v_machine.embedded,
      'trays', v_trays,
      'sales_kept', v_sales_kept,
      'manual_sales_deleted', v_manual_sales
    )
  );

  DELETE FROM public."vendingMachine" WHERE id = p_machine_id;

  RETURN jsonb_build_object(
    'machine_id', p_machine_id,
    'machine_name', v_machine.name,
    'device_id', v_machine.embedded,
    'trays', v_trays,
    'sales_kept', v_sales_kept,
    'manual_sales_deleted', v_manual_sales
  );
END;
$$;

REVOKE ALL ON FUNCTION public.delete_vending_machine(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_vending_machine(uuid) TO authenticated, service_role;
