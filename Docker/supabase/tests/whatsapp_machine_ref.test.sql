-- WhatsApp: the poster's machine code (#<first 8 hex of the machine id>)
-- assigns the chat to that machine. Rolled back. Plain ASSERTs.
BEGIN;
SET LOCAL TIMEZONE = 'UTC';

CREATE TEMP TABLE ctx (k text PRIMARY KEY, v uuid) ON COMMIT DROP;
CREATE FUNCTION pg_temp.c(text) RETURNS uuid LANGUAGE sql STABLE AS 'SELECT v FROM ctx WHERE k = $1';
CREATE FUNCTION pg_temp.ref(uuid) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT '#' || left($1::text, 8) $$;

INSERT INTO ctx VALUES
  ('co_a', gen_random_uuid()), ('co_b', gen_random_uuid()), ('ch_a', gen_random_uuid()),
  ('m_bahnhof', 'aaaa1111-0000-4000-8000-000000000001'), ('m_halle', 'bbbb2222-0000-4000-8000-000000000002'),
  ('m_twin1', 'cccc3333-0000-4000-8000-000000000003'), ('m_twin2', 'cccc3333-0000-4000-8000-000000000004'),
  ('m_foreign', 'dddd4444-0000-4000-8000-000000000005');

INSERT INTO public.companies (id, name) VALUES (pg_temp.c('co_a'), 'Ref A'), (pg_temp.c('co_b'), 'Ref B');
INSERT INTO public."vendingMachine" (id, company, name) VALUES
  (pg_temp.c('m_bahnhof'), pg_temp.c('co_a'), 'Bahnhof'),
  (pg_temp.c('m_halle'), pg_temp.c('co_a'), 'Halle'),
  (pg_temp.c('m_twin1'), pg_temp.c('co_a'), 'Zwilling 1'),
  (pg_temp.c('m_twin2'), pg_temp.c('co_a'), 'Zwilling 2'),
  (pg_temp.c('m_foreign'), pg_temp.c('co_b'), 'Fremd');
INSERT INTO public.whatsapp_channels (id, company_id, phone_number_id, waba_id, enabled, auto_assign_machine)
  VALUES (pg_temp.c('ch_a'), pg_temp.c('co_a'), '991', '9', true, false);

DO $$
DECLARE r record; m uuid;
BEGIN
  -- The code alone is enough, even with name matching switched off.
  SELECT * INTO r FROM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'r1', 'text', now() - interval '3 min',
    'DE.1', NULL, NULL, NULL, 'Hallo, ich habe ein Problem am Automat. ' || pg_temp.ref(pg_temp.c('m_bahnhof')));
  SELECT machine_id INTO m FROM public.whatsapp_conversations WHERE id = r.conversation_id;
  ASSERT m = pg_temp.c('m_bahnhof'), 'code assigns the machine';

  -- A message without a code keeps the assignment.
  PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'r2', 'text', now() - interval '2 min', 'DE.1', NULL, NULL, NULL, 'Halle');
  ASSERT (SELECT machine_id FROM public.whatsapp_conversations WHERE id = r.conversation_id) = pg_temp.c('m_bahnhof'),
    'no code, no change';

  -- The same customer at another machine: the new code wins. Upper case works.
  PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'r3', 'text', now() - interval '1 min', 'DE.1', NULL, NULL, NULL,
    'Jetzt hier ' || upper(pg_temp.ref(pg_temp.c('m_halle'))) || '.');
  ASSERT (SELECT machine_id FROM public.whatsapp_conversations WHERE id = r.conversation_id) = pg_temp.c('m_halle'),
    'a newer code moves the chat';

  -- Ambiguous or foreign codes assign nothing.
  ASSERT public.whatsapp_machine_ref(pg_temp.c('co_a'), 'x #cccc3333') IS NULL, 'shared prefix is ambiguous';
  ASSERT public.whatsapp_machine_ref(pg_temp.c('co_a'),
    pg_temp.ref(pg_temp.c('m_bahnhof')) || ' ' || pg_temp.ref(pg_temp.c('m_halle'))) IS NULL, 'two machines in one message';
  ASSERT public.whatsapp_machine_ref(pg_temp.c('co_a'), pg_temp.ref(pg_temp.c('m_foreign'))) IS NULL, 'other company';
  ASSERT public.whatsapp_machine_ref(pg_temp.c('co_a'), pg_temp.ref(pg_temp.c('m_bahnhof')) || 'ff') IS NULL,
    'longer hex run is not a code';
  ASSERT public.whatsapp_machine_ref(pg_temp.c('co_a'),
    pg_temp.ref(pg_temp.c('m_bahnhof')) || ' ' || pg_temp.ref(pg_temp.c('m_bahnhof'))) = pg_temp.c('m_bahnhof'),
    'the same code twice is fine';
  ASSERT public.whatsapp_machine_ref(pg_temp.c('co_a'), NULL) IS NULL, 'no text';
END $$;

ROLLBACK;
