-- WhatsApp inbox: ingest, statuses, sending, read state, tenant isolation.
-- Rolled back. Plain ASSERTs. Fake JWT for the authenticated path.
BEGIN;
SET LOCAL TIMEZONE = 'UTC';

CREATE TEMP TABLE ctx (k text PRIMARY KEY, v uuid) ON COMMIT DROP;
GRANT SELECT ON ctx TO authenticated;
CREATE FUNCTION pg_temp.c(text) RETURNS uuid LANGUAGE sql STABLE AS 'SELECT v FROM ctx WHERE k = $1';

INSERT INTO ctx SELECT k, gen_random_uuid() FROM unnest(ARRAY[
  'co_a','co_b','user_a','user_b','ch_a','ch_b','m_1','m_10','m_cafe','m_b','cid1','cid2','cid3','cid4']) k;

INSERT INTO public.companies (id, name) VALUES (pg_temp.c('co_a'), 'WA A'), (pg_temp.c('co_b'), 'WA B');
INSERT INTO auth.users (id, instance_id, email, created_at) VALUES
  (pg_temp.c('user_a'), '00000000-0000-0000-0000-000000000000', 'wa-a@test.local', now()),
  (pg_temp.c('user_b'), '00000000-0000-0000-0000-000000000000', 'wa-b@test.local', now());
INSERT INTO public.organization_members (company_id, user_id, role) VALUES
  (pg_temp.c('co_a'), pg_temp.c('user_a'), 'viewer'), (pg_temp.c('co_b'), pg_temp.c('user_b'), 'admin');
INSERT INTO public."vendingMachine" (id, company, name) VALUES
  (pg_temp.c('m_1'), pg_temp.c('co_a'), 'Halle 1'),
  (pg_temp.c('m_10'), pg_temp.c('co_a'), 'Halle 1 (Nord)'),
  (pg_temp.c('m_cafe'), pg_temp.c('co_a'), 'Café'),
  (pg_temp.c('m_b'), pg_temp.c('co_b'), 'Fremd');
INSERT INTO public.whatsapp_channels (id, company_id, phone_number_id, waba_id, enabled) VALUES
  (pg_temp.c('ch_a'), pg_temp.c('co_a'), '111', '1', true),
  (pg_temp.c('ch_b'), pg_temp.c('co_b'), '222', '2', true);
INSERT INTO public.whatsapp_secrets (channel_id, access_token, app_secret, verify_token)
  VALUES (pg_temp.c('ch_a'), 't', 's', 'v');

-- ── Ingest ──
DO $$
DECLARE
  ch uuid := pg_temp.c('ch_a');
  r record; r2 record; c public.whatsapp_conversations; n int;
BEGIN
  SELECT * INTO r FROM public.whatsapp_ingest_message(ch, 'w1', 'text', now() - interval '2 min',
    'DE.1', '491701', NULL, 'Erika', 'Hallo, ich habe ein Problem am Halle 1 (Nord).');
  ASSERT r.inserted AND r.display_name = 'Erika', 'first message is inserted';
  SELECT * INTO c FROM public.whatsapp_conversations WHERE id = r.conversation_id;
  ASSERT c.machine_id = pg_temp.c('m_10'), 'longest machine name wins, special characters are literal';
  ASSERT c.unread_count = 1 AND c.status = 'open', 'unread and open';

  SELECT * INTO r2 FROM public.whatsapp_ingest_message(ch, 'w1', 'text', now(), 'DE.1', '491701', NULL, NULL, 'dup');
  ASSERT NOT r2.inserted AND r2.message_id = r.message_id, 'redelivery inserts nothing';
  SELECT unread_count INTO n FROM public.whatsapp_conversations WHERE id = r.conversation_id;
  ASSERT n = 1, 'redelivery does not raise unread';

  -- Number hidden: only the user id arrives
  SELECT * INTO r2 FROM public.whatsapp_ingest_message(ch, 'w2', 'text', now() - interval '1 min', 'DE.1', NULL, 'erika', NULL, 'nochmal');
  ASSERT r2.conversation_id = r.conversation_id, 'same chat without a phone number';
  SELECT * INTO c FROM public.whatsapp_conversations WHERE id = r.conversation_id;
  ASSERT c.wa_id = '491701', 'known number is kept';

  -- An older message arriving late does not replace the preview
  PERFORM public.whatsapp_ingest_message(ch, 'w0', 'text', now() - interval '1 hour', 'DE.1', NULL, NULL, NULL, 'alt');
  SELECT * INTO c FROM public.whatsapp_conversations WHERE id = r.conversation_id;
  ASSERT c.last_message_preview = 'nochmal' AND c.unread_count = 3, 'late message counts but keeps the preview';

  -- Future timestamp is clamped
  SELECT * INTO r2 FROM public.whatsapp_ingest_message(ch, 'wf', 'text', now() + interval '9 days', 'DE.9', NULL, NULL, NULL, 'x');
  ASSERT (SELECT last_inbound_at <= now() FROM public.whatsapp_conversations WHERE id = r2.conversation_id), 'future clamped';

  -- Number handed to another person: never show them the old chat
  SELECT * INTO r2 FROM public.whatsapp_ingest_message(ch, 'w3', 'text', now(), 'DE.2', '491701', NULL, 'Neu', 'hi');
  ASSERT r2.conversation_id <> r.conversation_id, 'reassigned number opens a new chat';

  -- Phone-only chat and user id are joined once both are known
  SELECT * INTO r FROM public.whatsapp_ingest_message(ch, 'p1', 'text', now(), NULL, '4955', NULL, NULL, 'a');
  SELECT * INTO r2 FROM public.whatsapp_ingest_message(ch, 'p2', 'text', now(), 'DE.5', NULL, NULL, NULL, 'b');
  ASSERT r.conversation_id <> r2.conversation_id, 'not yet linkable';
  SELECT * INTO r FROM public.whatsapp_ingest_message(ch, 'p3', 'text', now(), 'DE.5', '4955', NULL, NULL, 'c');
  SELECT count(*) INTO n FROM public.whatsapp_messages WHERE conversation_id = r.conversation_id;
  ASSERT n = 3, 'chats are merged';
  ASSERT (SELECT unread_count FROM public.whatsapp_conversations WHERE id = r.conversation_id) = 3, 'unread is summed';

  -- Changed number
  ASSERT public.whatsapp_change_user(ch, 'DE.5', NULL, 'DE.6', '4966'), 'known customer';
  SELECT * INTO r2 FROM public.whatsapp_ingest_message(ch, 'p4', 'text', now(), 'DE.6', '4966', NULL, NULL, 'd');
  ASSERT r2.conversation_id = r.conversation_id, 'history survives a number change';
  ASSERT NOT public.whatsapp_change_user(ch, 'nobody', NULL, 'DE.7', NULL), 'unknown customer';

  -- Machine matching
  ASSERT public.whatsapp_match_machine(pg_temp.c('co_a'), 'Problem am café!') = pg_temp.c('m_cafe'), 'case-insensitive';
  ASSERT public.whatsapp_match_machine(pg_temp.c('co_a'), 'Halle 12 klemmt') IS NULL, 'whole words only';
  ASSERT public.whatsapp_match_machine(pg_temp.c('co_a'), 'Halle 1 oder Café') IS NULL, 'ambiguous';
  ASSERT public.whatsapp_match_machine(pg_temp.c('co_a'), 'Fremd') IS NULL, 'other company';
  ASSERT public.whatsapp_match_machine(pg_temp.c('co_a'), NULL) IS NULL, 'no text';
END $$;

-- ── Media jobs ──
DO $$
DECLARE r record; n int;
BEGIN
  SELECT * INTO r FROM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'v1', 'voice', now(), 'DE.1', NULL,
    NULL, NULL, NULL, NULL, 'media1', 'audio/ogg');
  ASSERT (SELECT media_status FROM public.whatsapp_messages WHERE id = r.message_id) = 'pending', 'media pending';
  SELECT count(*) INTO n FROM public.whatsapp_claim_jobs(5);
  ASSERT n = 1, 'one job claimed';
  SELECT count(*) INTO n FROM public.whatsapp_claim_jobs(5);
  ASSERT n = 0, 'a locked job is not handed out twice';
  UPDATE public.whatsapp_jobs SET locked_until = now() - interval '1 s';
  SELECT count(*) INTO n FROM public.whatsapp_claim_jobs(5);
  ASSERT n = 1, 'expired lock comes back';
END $$;

-- ── Fairness between companies, settings, retention ──
DO $$
DECLARE i int; got uuid[]; r record;
BEGIN
  DELETE FROM public.whatsapp_jobs;
  FOR i IN 1..5 LOOP
    PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'flood' || i, 'video', now(), 'DE.77', NULL, NULL, NULL, NULL, NULL, 'm' || i);
  END LOOP;
  PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_b'), 'b1', 'voice', now(), 'DE.1', NULL, NULL, NULL, 'Problem am Fremd', NULL, 'mb');
  SELECT array_agg(company_id) INTO got FROM public.whatsapp_claim_jobs(4, 1);
  ASSERT cardinality(got) = 2 AND pg_temp.c('co_b') = ANY(got), 'one slot per company, B is not held up by A';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_claim_jobs(4, 1)), 'limit counts running jobs';
  ASSERT (SELECT count(*) FROM public.whatsapp_claim_jobs(4, 2)) = 1, 'second slot of A';
  DELETE FROM public.whatsapp_jobs;

  UPDATE public.whatsapp_channels SET auto_assign_machine = false, retention_days = 10 WHERE id = pg_temp.c('ch_b');
  SELECT * INTO r FROM public.whatsapp_ingest_message(pg_temp.c('ch_b'), 'b2', 'text', now() - interval '20 days', 'DE.8', NULL, NULL, NULL, 'Problem am Fremd');
  ASSERT (SELECT machine_id IS NULL FROM public.whatsapp_conversations WHERE id = r.conversation_id), 'assignment switched off';
  PERFORM public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'a20', 'text', now() - interval '20 days', 'DE.77', NULL, NULL, NULL, 'x');
  PERFORM public.whatsapp_purge();
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_conversations WHERE id = r.conversation_id), 'expired chat gone';
  ASSERT EXISTS (SELECT 1 FROM public.whatsapp_messages WHERE wamid = 'a20'), 'other company keeps its own period';
  ASSERT EXISTS (SELECT 1 FROM public.whatsapp_messages WHERE wamid = 'b1'), 'recent message stays';
END $$;

-- ── Sending and statuses ──
DO $$
DECLARE
  ch uuid := pg_temp.c('ch_a'); co uuid := pg_temp.c('co_a'); u uuid := pg_temp.c('user_a');
  conv uuid; r record; r2 record; st text; ok boolean;
BEGIN
  SELECT id INTO conv FROM public.whatsapp_conversations WHERE channel_id = ch AND wa_user_id = 'DE.1';

  SELECT * INTO r FROM public.whatsapp_begin_send(co, conv, u, pg_temp.c('cid1'), 'Hallo',
    (SELECT id FROM public.whatsapp_messages WHERE wamid = 'w1'));
  ASSERT r.created AND r.reply_to_wamid = 'w1', 'send booked with quote';
  SELECT * INTO r2 FROM public.whatsapp_begin_send(co, conv, u, pg_temp.c('cid1'), 'Hallo');
  ASSERT NOT r2.created AND r2.message_id = r.message_id, 'same client_id never sends twice';

  -- A send whose process died becomes 'unknown' instead of hanging forever
  SELECT * INTO r2 FROM public.whatsapp_begin_send(co, conv, u, pg_temp.c('cid4'), 'hängt');
  UPDATE public.whatsapp_messages SET created_at = now() - interval '3 minutes' WHERE id = r2.message_id;
  PERFORM public.whatsapp_housekeeping();
  ASSERT (SELECT status = 'unknown' FROM public.whatsapp_messages WHERE id = r2.message_id), 'dead send is unclear';
  ASSERT (SELECT status = 'sending' FROM public.whatsapp_messages WHERE id = r.message_id), 'fresh send is left alone';
  ASSERT (SELECT started FROM public.whatsapp_retry_send(co, r2.message_id)), 'retry starts';
  ASSERT NOT (SELECT started FROM public.whatsapp_retry_send(co, r2.message_id)), 'only once';
  PERFORM public.whatsapp_finish_send(r2.message_id, 'failed');

  -- Media: only this company's own upload for this very message
  FOREACH st IN ARRAY ARRAY[pg_temp.c('co_b') || '/outgoing/' || pg_temp.c('cid3') || '/a.jpg',
                            co || '/outgoing/' || pg_temp.c('cid1') || '/a.jpg', co || '/x/a.jpg', NULL,
                            co || '/outgoing/' || pg_temp.c('cid3') || '/..', co || '/outgoing/' || pg_temp.c('cid3') || '/',
                            co || '/outgoing/' || pg_temp.c('cid3') || '/../../../' || pg_temp.c('co_b') || '/a.jpg'] LOOP
    -- The file exists, so only the path can be the reason.
    INSERT INTO storage.objects (bucket_id, name) SELECT 'whatsapp-media', st WHERE st IS NOT NULL;
    ok := false;
    BEGIN PERFORM public.whatsapp_begin_send(co, conv, u, pg_temp.c('cid3'), NULL, NULL, 'image', st);
    EXCEPTION WHEN no_data_found THEN ok := true; END;
    ASSERT ok, 'foreign path refused: ' || coalesce(st, 'null');
  END LOOP;
  st := co || '/outgoing/' || pg_temp.c('cid3') || '/a.jpg';
  INSERT INTO storage.objects (bucket_id, name, metadata) VALUES ('whatsapp-media', st, '{"size": 7}');
  SELECT * INTO r2 FROM public.whatsapp_begin_send(co, conv, u, pg_temp.c('cid3'), NULL, NULL, 'image', st);
  ASSERT (SELECT file_size = 7 AND media_status = 'pending' FROM public.whatsapp_messages WHERE id = r2.message_id), 'media booked';
  ASSERT (SELECT count(*) FROM public.whatsapp_jobs WHERE message_id = r2.message_id AND kind = 'send') = 1, 'send job';
  ASSERT public.whatsapp_storage_bytes(co) = 7, 'storage counted per company';
  UPDATE public.whatsapp_messages SET created_at = now() - interval '1 hour' WHERE id = r2.message_id;
  PERFORM public.whatsapp_housekeeping();
  ASSERT (SELECT status = 'sending' FROM public.whatsapp_messages WHERE id = r2.message_id), 'a waiting job is not dead';
  DELETE FROM public.whatsapp_messages WHERE id = r2.message_id;
  ASSERT EXISTS (SELECT 1 FROM public.whatsapp_file_deletions WHERE path = st), 'file is queued for deletion';

  -- Statuses overtake our own bookkeeping
  PERFORM public.whatsapp_apply_status(ch, 'o1', 'delivered');
  PERFORM public.whatsapp_apply_status(ch, 'o1', 'sent');
  PERFORM public.whatsapp_finish_send(r.message_id, 'sent', 'o1');
  SELECT status INTO st FROM public.whatsapp_messages WHERE id = r.message_id;
  ASSERT st = 'delivered', 'early statuses are picked up, got ' || st;
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_early_statuses WHERE wamid = 'o1'), 'and removed';

  PERFORM public.whatsapp_apply_status(ch, 'o1', 'read');
  PERFORM public.whatsapp_apply_status(ch, 'o1', 'delivered');
  PERFORM public.whatsapp_apply_status(ch, 'o1', 'failed', 1, 'x');
  SELECT status INTO st FROM public.whatsapp_messages WHERE id = r.message_id;
  ASSERT st = 'read', 'never backwards';
  ASSERT NOT public.whatsapp_apply_status(ch, 'o1', 'brandnew'), 'unknown status is ignored';

  SELECT * INTO r FROM public.whatsapp_begin_send(co, conv, u, pg_temp.c('cid2'), 'zwei');
  PERFORM public.whatsapp_finish_send(r.message_id, 'sent', 'o2');
  PERFORM public.whatsapp_apply_status(ch, 'o2', 'failed', 131047, 'window');
  PERFORM public.whatsapp_apply_status(ch, 'o2', 'sent');
  ASSERT (SELECT status = 'failed' AND error_code = 131047 FROM public.whatsapp_messages WHERE id = r.message_id),
    'late sent does not undo failed';

  -- A finished send is final for a second finisher
  PERFORM public.whatsapp_finish_send(r.message_id, 'unknown');
  ASSERT (SELECT status = 'failed' FROM public.whatsapp_messages WHERE id = r.message_id), 'finish only from sending';

  -- Reactions
  ASSERT public.whatsapp_ingest_reaction(ch, 'o1', '👍', now()), 'reaction stored';
  ASSERT (SELECT reaction_in = '👍' FROM public.whatsapp_messages WHERE wamid = 'o1'), 'emoji';
  PERFORM public.whatsapp_ingest_reaction(ch, 'o1', NULL, now());
  ASSERT (SELECT reaction_in IS NULL FROM public.whatsapp_messages WHERE wamid = 'o1'), 'reaction removed';

  -- 24 h window
  UPDATE public.whatsapp_conversations SET last_inbound_at = now() - interval '25 hours' WHERE id = conv;
  ok := false;
  BEGIN PERFORM public.whatsapp_begin_send(co, conv, u, gen_random_uuid(), 'spät');
  EXCEPTION WHEN raise_exception THEN ok := SQLERRM = 'window_closed'; END;
  ASSERT ok, 'closed window refuses';

  ok := false;
  BEGIN PERFORM public.whatsapp_retry_send(co, (SELECT id FROM public.whatsapp_messages WHERE wamid = 'o2'));
  EXCEPTION WHEN raise_exception THEN ok := SQLERRM = 'window_closed'; END;
  ASSERT ok, 'retry respects the window';

  -- Foreign conversation
  ok := false;
  BEGIN PERFORM public.whatsapp_begin_send(pg_temp.c('co_b'), conv, u, gen_random_uuid(), 'x');
  EXCEPTION WHEN no_data_found THEN ok := true; END;
  ASSERT ok, 'other company cannot send';
END $$;

-- ── As a member of company A ──
SELECT set_config('request.jwt.claims', json_build_object('sub', pg_temp.c('user_a'), 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', pg_temp.c('user_a')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE conv uuid; seen uuid; w text; n int; ok boolean;
BEGIN
  SELECT id INTO conv FROM public.whatsapp_conversations WHERE wa_user_id = 'DE.1';
  ASSERT conv IS NOT NULL, 'member reads own chats';

  ok := false;
  BEGIN PERFORM 1 FROM public.whatsapp_secrets; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
  ASSERT ok, 'secrets are not readable';
  ok := false;
  BEGIN PERFORM public.whatsapp_claim_jobs(1); EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
  ASSERT ok, 'service functions are not callable';
  ok := false;
  BEGIN UPDATE public.whatsapp_messages SET body = 'x'; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
  ASSERT ok, 'no direct writes';

  PERFORM public.whatsapp_update_conversation(conv, jsonb_build_object('custom_name', ' Erika M. ', 'status', 'done'));
  ASSERT (SELECT custom_name = 'Erika M.' AND status = 'done' AND machine_id IS NOT NULL
            FROM public.whatsapp_conversations WHERE id = conv), 'patch leaves other fields alone';
  PERFORM public.whatsapp_update_conversation(conv, '{"machine_id": null}');
  ASSERT (SELECT machine_id IS NULL FROM public.whatsapp_conversations WHERE id = conv), 'machine cleared';
  ok := false;
  BEGIN PERFORM public.whatsapp_update_conversation(conv, jsonb_build_object('machine_id', pg_temp.c('m_b')));
  EXCEPTION WHEN no_data_found THEN ok := true; END;
  ASSERT ok, 'foreign machine refused';
END $$;
RESET ROLE;

-- A new message reopens the chat and stays unread when it arrives after the
-- one the member had on screen. (created_at is fixed inside one transaction.)
SELECT public.whatsapp_ingest_message(pg_temp.c('ch_a'), 'late', 'text', now(), 'DE.1', NULL, NULL, NULL, 'neu');
UPDATE public.whatsapp_messages SET created_at = now() + interval '1 s' WHERE wamid = 'late';
SET LOCAL ROLE authenticated;
DO $$
DECLARE conv uuid; n int; w text;
BEGIN
  SELECT id, unread_count INTO conv, n FROM public.whatsapp_conversations WHERE wa_user_id = 'DE.1' AND status = 'open';
  ASSERT n = 5, 'five unread, got ' || coalesce(n::text, 'not open');
  w := public.whatsapp_mark_read(conv, (SELECT id FROM public.whatsapp_messages WHERE wamid = 'w1'));
  ASSERT w IS NOT NULL, 'returns a wamid for the receipt';
  ASSERT (SELECT unread_count FROM public.whatsapp_conversations WHERE id = conv) = 1, 'later message stays unread';
  ASSERT public.whatsapp_mark_read(conv, (SELECT id FROM public.whatsapp_messages WHERE wamid = 'w1')) IS NULL, 'nothing left to mark';
END $$;
RESET ROLE;

-- ── Two people in one chat ──
DO $$
DECLARE
  co uuid := pg_temp.c('co_a'); u uuid := pg_temp.c('user_a'); colleague uuid := gen_random_uuid();
  conv uuid; seen uuid; refused boolean := false; k uuid := gen_random_uuid();
BEGIN
  INSERT INTO auth.users (id, email, created_at) VALUES (colleague, 'colleague@t.local', now());
  INSERT INTO public.users (id, email, first_name, created_at) VALUES (colleague, 'colleague@t.local', 'Ben', now())
    ON CONFLICT (id) DO UPDATE SET first_name = 'Ben';
  INSERT INTO public.organization_members (company_id, user_id, role) VALUES (co, colleague, 'viewer');
  SELECT id INTO conv FROM public.whatsapp_conversations WHERE wa_user_id = 'DE.1' AND company_id = co;
  UPDATE public.whatsapp_conversations SET last_inbound_at = now() WHERE id = conv;
  -- One transaction = one now(), so the times are set by hand.
  UPDATE public.whatsapp_messages SET created_at = now() - interval '1 hour' WHERE conversation_id = conv;
  INSERT INTO public.whatsapp_messages (company_id, channel_id, conversation_id, direction, type, body, created_at)
    SELECT co, channel_id, conv, 'in', 'text', 'Frage', now() - interval '1 minute'
      FROM public.whatsapp_conversations WHERE id = conv RETURNING id INTO seen;
  PERFORM public.whatsapp_begin_send(co, conv, colleague, gen_random_uuid(), 'Antwort', p_seen_message_id => seen);
  BEGIN PERFORM public.whatsapp_begin_send(co, conv, u, k, 'auch', p_seen_message_id => seen);
  EXCEPTION WHEN raise_exception THEN refused := SQLERRM = 'newer_reply'; END;
  ASSERT refused, 'second reply is held back';
  ASSERT (SELECT created FROM public.whatsapp_begin_send(co, conv, u, k, 'auch')), 'goes out once confirmed';
  ASSERT (SELECT NOT created FROM public.whatsapp_begin_send(co, conv, u, k, 'auch', p_seen_message_id => seen)),
    'a repeat of a booked send is answered, not refused';
  -- "Send again" follows the same rule.
  UPDATE public.whatsapp_messages SET status = 'failed', created_at = now() - interval '30 seconds' WHERE client_id = k RETURNING id INTO seen;
  refused := false;
  BEGIN PERFORM public.whatsapp_retry_send(co, seen, u, seen);
  EXCEPTION WHEN raise_exception THEN refused := SQLERRM = 'newer_reply'; END;
  ASSERT refused, 'a retry is held back too';
  ASSERT (SELECT status = 'failed' FROM public.whatsapp_messages WHERE id = seen), 'and changes nothing';
  ASSERT (SELECT started FROM public.whatsapp_retry_send(co, seen, u,
    (SELECT id FROM public.whatsapp_messages WHERE conversation_id = conv AND sent_by = colleague))), 'goes out once the reply is known';
  UPDATE public.whatsapp_messages SET status = 'failed' WHERE conversation_id = conv AND sent_by = colleague;
  ASSERT (SELECT created FROM public.whatsapp_begin_send(co, conv, u, gen_random_uuid(), 'x', p_seen_message_id => seen)),
    'own replies and failed ones do not count';

  PERFORM set_config('request.jwt.claims', json_build_object('sub', colleague, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', colleague::text, true);
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_presence_update(conv, 'typing')), 'oneself is not listed';
  PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', u::text, true);
  ASSERT (SELECT name || state FROM public.whatsapp_presence_update(conv, 'viewing')) = 'Bentyping', 'colleague is typing';
  PERFORM set_config('request.jwt.claims', json_build_object('sub', pg_temp.c('user_b'), 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', pg_temp.c('user_b')::text, true);
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_presence_update(conv, 'typing')), 'B sees nobody of A';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_presence WHERE user_id = pg_temp.c('user_b')), 'B cannot appear in a chat of A';
  UPDATE public.whatsapp_presence SET updated_at = now() - interval '2 minutes';
  PERFORM set_config('request.jwt.claim.sub', u::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_presence_update()), 'a dead client disappears';
END $$;

-- ── As company B ──
SELECT set_config('request.jwt.claims', json_build_object('sub', pg_temp.c('user_b'), 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', pg_temp.c('user_b')::text, true);
SELECT set_config('test.conv', (SELECT id::text FROM public.whatsapp_conversations WHERE wa_user_id = 'DE.1' AND company_id = pg_temp.c('co_a')), true);
UPDATE public.whatsapp_messages SET media_status = 'failed' WHERE wamid = 'v1';
SELECT set_config('test.msg', (SELECT id::text FROM public.whatsapp_messages WHERE wamid = 'v1'), true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE ok boolean := false;
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_conversations WHERE company_id <> pg_temp.c('co_b')), 'B sees no chats of A';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_messages WHERE company_id <> pg_temp.c('co_b')), 'B sees no messages of A';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_presence), 'B sees no presence of A';
  ASSERT NOT public.whatsapp_retry_media((current_setting('test.msg'))::uuid), 'B cannot reload media of A';
  ASSERT (SELECT count(*) FROM public.whatsapp_channels) = 1, 'B sees its own channel only';
  BEGIN PERFORM public.whatsapp_update_conversation(current_setting('test.conv')::uuid, '{"status":"done"}');
  EXCEPTION WHEN no_data_found THEN ok := true; END;
  ASSERT ok, 'B cannot change chats of A';
END $$;
RESET ROLE;

-- ── Company deletion takes everything along ──
SELECT public.delete_company_and_data(pg_temp.c('co_a'));
DO $$ BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_messages WHERE company_id = pg_temp.c('co_a')), 'messages gone';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_secrets WHERE channel_id = pg_temp.c('ch_a')), 'secrets gone';
END $$;

ROLLBACK;
