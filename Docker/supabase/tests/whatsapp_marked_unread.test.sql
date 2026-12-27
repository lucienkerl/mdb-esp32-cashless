-- WhatsApp "mark as unread": set by a member, cleared when somebody opens the chat.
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

-- ── Ben marks it unread; Carla (other company) cannot ──
SELECT pg_temp.as_user('ben');
SET LOCAL ROLE authenticated;
SELECT public.whatsapp_update_conversation(pg_temp.c('conv'), '{"marked_unread": true}');
RESET ROLE;
DO $$ BEGIN
  ASSERT (SELECT marked_unread FROM public.whatsapp_conversations WHERE id = pg_temp.c('conv')), 'marked';
  ASSERT (SELECT status FROM public.whatsapp_conversations WHERE id = pg_temp.c('conv')) = 'open', 'status untouched';
END $$;

SELECT pg_temp.as_user('carla');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
  BEGIN
    PERFORM public.whatsapp_update_conversation(pg_temp.c('conv'), '{"marked_unread": false}');
    RAISE EXCEPTION 'carla should not reach the chat';
  EXCEPTION WHEN no_data_found THEN NULL;
  END;
END $$;
RESET ROLE;

-- ── Anna opens it: the mark is gone, even though her position does not move ──
SELECT pg_temp.as_user('anna');
SET LOCAL ROLE authenticated;
SELECT public.whatsapp_member_seen(pg_temp.c('conv'), pg_temp.c('w3'));
SELECT public.whatsapp_update_conversation(pg_temp.c('conv'), '{"marked_unread": true}');
SELECT public.whatsapp_member_seen(pg_temp.c('conv'), pg_temp.c('w3'));
RESET ROLE;
DO $$ BEGIN
  ASSERT NOT (SELECT marked_unread FROM public.whatsapp_conversations WHERE id = pg_temp.c('conv')), 'seen clears the mark';
END $$;

-- ── The read receipt clears it too, with nothing left to count ──
SELECT pg_temp.as_user('ben');
SET LOCAL ROLE authenticated;
SELECT public.whatsapp_mark_read(pg_temp.c('conv'), pg_temp.c('w3'));
SELECT public.whatsapp_update_conversation(pg_temp.c('conv'), '{"marked_unread": true}');
SELECT public.whatsapp_mark_read(pg_temp.c('conv'), pg_temp.c('w3'));
RESET ROLE;
DO $$ BEGIN
  ASSERT NOT (SELECT marked_unread FROM public.whatsapp_conversations WHERE id = pg_temp.c('conv')), 'mark_read clears the mark';
  ASSERT (SELECT unread_count FROM public.whatsapp_conversations WHERE id = pg_temp.c('conv')) = 0, 'count stays at 0';
END $$;

ROLLBACK;
