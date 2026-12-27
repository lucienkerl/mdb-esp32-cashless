-- WhatsApp message info: who in the team read how far, status times.
-- Rolled back. Plain ASSERTs. Fake JWT for the authenticated path.
BEGIN;
SET LOCAL TIMEZONE = 'UTC';

CREATE TEMP TABLE ctx (k text PRIMARY KEY, v uuid) ON COMMIT DROP;
GRANT SELECT ON ctx TO authenticated;
CREATE FUNCTION pg_temp.c(text) RETURNS uuid LANGUAGE sql STABLE AS 'SELECT v FROM ctx WHERE k = $1';
CREATE FUNCTION pg_temp.as_user(text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', pg_temp.c($1), 'role', 'authenticated')::text, true)
$$;

INSERT INTO ctx SELECT k, gen_random_uuid() FROM unnest(ARRAY[
  'co_a','co_b','anna','ben','carla','ch_a','cid1']) k;

INSERT INTO public.companies (id, name) VALUES (pg_temp.c('co_a'), 'RM A'), (pg_temp.c('co_b'), 'RM B');
INSERT INTO auth.users (id, instance_id, email, created_at) VALUES
  (pg_temp.c('anna'), '00000000-0000-0000-0000-000000000000', 'anna@test.local', now()),
  (pg_temp.c('ben'), '00000000-0000-0000-0000-000000000000', 'ben@test.local', now()),
  (pg_temp.c('carla'), '00000000-0000-0000-0000-000000000000', 'carla@test.local', now());
INSERT INTO public.users (id, first_name, last_name, email) VALUES
  (pg_temp.c('anna'), 'Anna', 'A', 'anna@test.local'),
  (pg_temp.c('ben'), 'Ben', NULL, 'ben@test.local'),
  (pg_temp.c('carla'), NULL, NULL, 'carla@test.local')
ON CONFLICT (id) DO UPDATE SET first_name = excluded.first_name, last_name = excluded.last_name;
INSERT INTO public.organization_members (company_id, user_id, role) VALUES
  (pg_temp.c('co_a'), pg_temp.c('anna'), 'admin'),
  (pg_temp.c('co_a'), pg_temp.c('ben'), 'viewer'),
  (pg_temp.c('co_b'), pg_temp.c('carla'), 'admin');
INSERT INTO public.whatsapp_channels (id, company_id, phone_number_id, waba_id, enabled) VALUES
  (pg_temp.c('ch_a'), pg_temp.c('co_a'), '111', '1', true);

-- Three incoming messages, one minute apart, and Anna's reply.
DO $$
DECLARE r record; conv uuid; o record;
BEGIN
  SELECT * INTO r FROM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'w1', 'text', now() - interval '3 min',
    'DE.1', '491701', NULL, 'Erika', 'eins');
  conv := r.conversation_id;
  PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'w2', 'text', now() - interval '2 min',
    'DE.1', '491701', NULL, 'Erika', 'zwei');
  PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'w3', 'text', now() - interval '1 min',
    'DE.1', '491701', NULL, 'Erika', 'drei');
  UPDATE public.whatsapp_messages SET created_at = wa_timestamp WHERE conversation_id = conv;
  SELECT * INTO o FROM public.whatsapp_begin_send(pg_temp.c('co_a'), conv, pg_temp.c('anna'), pg_temp.c('cid1'), 'Antwort');
  INSERT INTO ctx VALUES ('conv', conv), ('out', o.message_id);
END $$;
INSERT INTO ctx SELECT 'w' || right(wamid, 1), id FROM public.whatsapp_messages WHERE wamid IN ('w1', 'w2', 'w3');

-- ── Ben reads up to w2, later up to w3; Anna only through the read receipt ──
SELECT pg_temp.as_user('ben');
SET LOCAL ROLE authenticated;
SELECT public.whatsapp_member_seen(pg_temp.c('conv'), pg_temp.c('w2'));
SELECT pg_sleep(0.01);
SELECT public.whatsapp_member_seen(pg_temp.c('conv'), pg_temp.c('w1'));  -- backwards: no new mark
SELECT public.whatsapp_member_seen(pg_temp.c('conv'), pg_temp.c('w3'));
RESET ROLE;
SELECT pg_temp.as_user('anna');
SET LOCAL ROLE authenticated;
SELECT public.whatsapp_mark_read(pg_temp.c('conv'), pg_temp.c('w1'));
RESET ROLE;

DO $$
DECLARE marks int; i1 jsonb; i3 jsonb; io jsonb; ben1 timestamptz; ben3 timestamptz;
BEGIN
  SELECT count(*) INTO marks FROM public.whatsapp_read_marks WHERE user_id = pg_temp.c('ben');
  ASSERT marks = 2, format('only forward moves are stored, got %s', marks);
  ASSERT (SELECT count(*) FROM public.whatsapp_read_marks WHERE user_id = pg_temp.c('anna')) = 1,
    'mark_read records the reader too';

  PERFORM pg_temp.as_user('ben');
  SET LOCAL ROLE authenticated;
  i1 := public.whatsapp_message_info(pg_temp.c('w1'));
  i3 := public.whatsapp_message_info(pg_temp.c('w3'));
  io := public.whatsapp_message_info(pg_temp.c('out'));
  RESET ROLE;

  ASSERT jsonb_array_length(i1->'members') = 2, 'every member of the company, nobody else';
  SELECT (m->>'read_at')::timestamptz INTO ben1 FROM jsonb_array_elements(i1->'members') m WHERE m->>'name' = 'Ben';
  SELECT (m->>'read_at')::timestamptz INTO ben3 FROM jsonb_array_elements(i3->'members') m WHERE m->>'name' = 'Ben';
  ASSERT ben1 IS NOT NULL AND ben3 > ben1, 'w1 read with the first mark, w3 only with the later one';
  ASSERT (SELECT m->>'read_at' FROM jsonb_array_elements(i1->'members') m WHERE m->>'name' = 'Anna A') IS NOT NULL,
    'Anna read w1';
  ASSERT (SELECT m->>'read_at' FROM jsonb_array_elements(i3->'members') m WHERE m->>'name' = 'Anna A') IS NULL,
    'Anna did not get to w3';
  ASSERT (i3->'members'->0->>'name') = 'Ben', 'readers first, not-yet-readers last';
  ASSERT (i1->>'team_read_at') IS NOT NULL, 'team read time comes along';

  ASSERT (io->>'sent_by')::uuid = pg_temp.c('anna'), 'sender';
  ASSERT (SELECT (m->>'read_at')::timestamptz FROM jsonb_array_elements(io->'members') m WHERE m->>'name' = 'Anna A')
         = (SELECT created_at FROM public.whatsapp_messages WHERE id = pg_temp.c('out')), 'the sender saw it when writing';
  ASSERT (SELECT m->>'read_at' FROM jsonb_array_elements(io->'members') m WHERE m->>'name' = 'Ben') IS NULL,
    'Ben stopped before the reply';
END $$;

-- ── Status times ──
DO $$
DECLARE t jsonb;
BEGIN
  PERFORM public.whatsapp_finish_send(pg_temp.c('out'), 'sent', 'o1');
  PERFORM public.whatsapp_apply_status(pg_temp.c('ch_a'), 'o1', 'read');
  PERFORM public.whatsapp_apply_status(pg_temp.c('ch_a'), 'o1', 'delivered');  -- overtaken, still stamped
  PERFORM public.whatsapp_apply_status(pg_temp.c('ch_a'), 'o1', 'read');       -- repeat keeps the first time
  SELECT status_times INTO t FROM public.whatsapp_messages WHERE id = pg_temp.c('out');
  ASSERT t ?& ARRAY['sent', 'delivered', 'read'], format('all three stamped: %s', t);
  ASSERT (SELECT status FROM public.whatsapp_messages WHERE id = pg_temp.c('out')) = 'read', 'status still ranked';
END $$;

-- ── Other company ──
SELECT pg_temp.as_user('carla');
SET LOCAL ROLE authenticated;
DO $$
DECLARE ok boolean := false;
BEGIN
  BEGIN PERFORM public.whatsapp_message_info(pg_temp.c('w1'));
  EXCEPTION WHEN no_data_found THEN ok := true; END;
  ASSERT ok, 'B cannot read the info of A';
  ok := false;
  BEGIN PERFORM public.whatsapp_member_seen(pg_temp.c('conv'), pg_temp.c('w1'));
  EXCEPTION WHEN no_data_found THEN ok := true; END;
  ASSERT ok, 'B cannot leave marks in A';
  ok := false;
  BEGIN PERFORM count(*) FROM public.whatsapp_read_marks;
  EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
  ASSERT ok, 'marks are not readable directly';
END $$;
RESET ROLE;

ROLLBACK;
