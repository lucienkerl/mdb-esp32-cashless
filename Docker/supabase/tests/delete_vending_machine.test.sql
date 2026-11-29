-- delete_vending_machine: admin-only, own company only; the device survives
-- unassigned, device sales and Stripe payments survive without the machine
-- reference, hand-entered sales and everything machine-only go with it, and
-- one machine_deleted activity entry is written.
-- Rolled back. Plain ASSERTs. Fake JWT for the authenticated path.
BEGIN;
SET LOCAL TIMEZONE = 'UTC';

DO $$
DECLARE
  v_company  uuid := gen_random_uuid();
  v_other_co uuid := gen_random_uuid();
  v_admin    uuid := gen_random_uuid();
  v_viewer   uuid := gen_random_uuid();
  v_dev      uuid := gen_random_uuid();
  v_cola     uuid := gen_random_uuid();
  v_machine  uuid;
  v_other_m  uuid;
  v_tray     uuid;
  v_res      jsonb;
  v_failed   boolean;
BEGIN
  INSERT INTO public.companies (id, name) VALUES (v_company, 'Delete Co'), (v_other_co, 'Other Co');
  INSERT INTO auth.users (id, instance_id, email, created_at) VALUES
    (v_admin,  '00000000-0000-0000-0000-000000000000', 'delete-admin@test.local', now()),
    (v_viewer, '00000000-0000-0000-0000-000000000000', 'delete-viewer@test.local', now());
  INSERT INTO public.users (id, company, email) VALUES
    (v_admin, v_company, 'delete-admin@test.local'),
    (v_viewer, v_company, 'delete-viewer@test.local')
    ON CONFLICT (id) DO UPDATE SET company = EXCLUDED.company;
  INSERT INTO public.organization_members (company_id, user_id, role) VALUES
    (v_company, v_admin, 'admin'), (v_company, v_viewer, 'viewer');
  INSERT INTO public.embeddeds (id, company, owner_id, status, status_at)
    VALUES (v_dev, v_company, v_admin, 'online', now());
  INSERT INTO public."vendingMachine" (name, company, embedded)
    VALUES ('Testautomat', v_company, v_dev) RETURNING id INTO v_machine;
  INSERT INTO public."vendingMachine" (name, company)
    VALUES ('Fremd', v_other_co) RETURNING id INTO v_other_m;
  INSERT INTO public.products (id, name, company) VALUES (v_cola, 'Cola', v_company);
  INSERT INTO public.machine_trays (machine_id, item_number, product_id, capacity, current_stock)
    VALUES (v_machine, 11, v_cola, 10, 4) RETURNING id INTO v_tray;

  -- Two device sales (machine_id stamped by the sales trigger) and one by hand.
  INSERT INTO public.sales (embedded_id, item_number, item_price, channel)
    VALUES (v_dev, 11, 1.5, 'cashless'), (v_dev, 11, 1.5, 'cash');
  INSERT INTO public.sales (machine_id, item_number, item_price, channel)
    VALUES (v_machine, 11, 1.5, 'cash');
  ASSERT (SELECT count(*) FROM public.sales WHERE machine_id = v_machine) = 3,
    'setup: three sales on the machine';

  INSERT INTO public.payments (stripe_payment_intent_id, company_id, machine_id, embedded_id,
                               product_name, slot, amount_cents)
    VALUES ('pi_delete_test', v_company, v_machine, v_dev, 'Cola', 11, 150);

  -- ─── 1. A viewer may not delete ─────────────────────────────────────────
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_viewer::text, 'role', 'authenticated')::text, true);
  v_failed := false;
  BEGIN
    PERFORM public.delete_vending_machine(v_machine);
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  ASSERT v_failed, 'viewer must not delete a machine';

  -- ─── 2. An admin may not delete another company's machine ──────────────
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_admin::text, 'role', 'authenticated')::text, true);
  v_failed := false;
  BEGIN
    PERFORM public.delete_vending_machine(v_other_m);
  EXCEPTION WHEN no_data_found THEN v_failed := true;
  END;
  ASSERT v_failed, 'foreign machine must look like it does not exist';
  ASSERT EXISTS (SELECT 1 FROM public."vendingMachine" WHERE id = v_other_m), 'foreign machine untouched';

  -- ─── 3. The admin deletes their machine ─────────────────────────────────
  v_res := public.delete_vending_machine(v_machine);
  ASSERT v_res->>'machine_name' = 'Testautomat', 'result names the machine';
  ASSERT (v_res->>'sales_kept')::int = 2, 'two device sales kept';
  ASSERT (v_res->>'manual_sales_deleted')::int = 1, 'one hand-entered sale deleted';
  ASSERT (v_res->>'trays')::int = 1, 'one slot counted';

  ASSERT NOT EXISTS (SELECT 1 FROM public."vendingMachine" WHERE id = v_machine), 'machine gone';
  ASSERT NOT EXISTS (SELECT 1 FROM public.machine_trays WHERE machine_id = v_machine), 'slots gone';
  ASSERT NOT EXISTS (SELECT 1 FROM public.machine_product_offerings WHERE machine_id = v_machine), 'offerings gone';
  ASSERT NOT EXISTS (SELECT 1 FROM public.machine_product_removals WHERE machine_id = v_machine), 'no removal rows left';

  ASSERT EXISTS (SELECT 1 FROM public.embeddeds WHERE id = v_dev), 'device survives';
  ASSERT NOT EXISTS (SELECT 1 FROM public."vendingMachine" WHERE embedded = v_dev), 'device is unassigned';
  ASSERT (SELECT count(*) FROM public.sales WHERE embedded_id = v_dev AND machine_id IS NULL) = 2,
    'device sales survive without the machine reference';
  ASSERT NOT EXISTS (SELECT 1 FROM public.sales WHERE embedded_id IS NULL AND machine_id IS NULL),
    'no orphaned hand-entered sale left behind';
  ASSERT EXISTS (SELECT 1 FROM public.payments WHERE stripe_payment_intent_id = 'pi_delete_test' AND machine_id IS NULL),
    'Stripe payment survives without the machine reference';

  ASSERT EXISTS (
    SELECT 1 FROM public.activity_log
     WHERE company_id = v_company AND action = 'machine_deleted'
       AND entity_id = v_machine::text AND user_id = v_admin
       AND metadata->>'machine_name' = 'Testautomat'
  ), 'machine_deleted is logged with the admin as author';

  -- ─── 4. Deleting again: not found ───────────────────────────────────────
  v_failed := false;
  BEGIN
    PERFORM public.delete_vending_machine(v_machine);
  EXCEPTION WHEN no_data_found THEN v_failed := true;
  END;
  ASSERT v_failed, 'a deleted machine is not found';

  PERFORM set_config('request.jwt.claims', '', true);
  RAISE NOTICE 'delete_vending_machine: all assertions passed';
END $$;

ROLLBACK;
