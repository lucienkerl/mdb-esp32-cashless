-- WhatsApp templates: writing again after the 24-hour window. Rolled back.
BEGIN;
SET LOCAL TIMEZONE = 'UTC';

CREATE TEMP TABLE ctx (k text PRIMARY KEY, v uuid) ON COMMIT DROP;
CREATE FUNCTION pg_temp.c(text) RETURNS uuid LANGUAGE sql STABLE AS 'SELECT v FROM ctx WHERE k = $1';
INSERT INTO ctx SELECT k, gen_random_uuid() FROM unnest(ARRAY['co','co_b','user','ch','cid1','cid2','cid3']) k;

INSERT INTO public.companies (id, name) VALUES (pg_temp.c('co'), 'Tpl'), (pg_temp.c('co_b'), 'Tpl B');
INSERT INTO auth.users (id, instance_id, email, created_at)
  VALUES (pg_temp.c('user'), '00000000-0000-0000-0000-000000000000', 'tpl@test.local', now());
INSERT INTO public.whatsapp_channels (id, company_id, phone_number_id, waba_id, enabled)
  VALUES (pg_temp.c('ch'), pg_temp.c('co'), '771', '7', true);

DO $$
DECLARE r record; conv uuid; msg uuid; tpl jsonb := '{"name":"rueckmeldung","language":"de","category":"utility","params":["Erika"]}';
BEGIN
  SELECT conversation_id INTO conv FROM public.whatsapp_ingest_message(pg_temp.c('ch'), 'old1', 'text',
    now() - interval '3 days', 'DE.1', '491701', NULL, NULL, 'Automat leer');

  -- Text is refused outside the window, a template goes through.
  BEGIN
    PERFORM public.whatsapp_begin_send(pg_temp.c('co'), conv, pg_temp.c('user'), pg_temp.c('cid1'), 'hallo');
    RAISE EXCEPTION 'text went through';
  EXCEPTION WHEN raise_exception THEN
    ASSERT SQLERRM = 'window_closed', SQLERRM;
  END;
  SELECT * INTO r FROM public.whatsapp_begin_template_send(pg_temp.c('co'), conv, pg_temp.c('user'), pg_temp.c('cid2'),
    'Hallo Erika', tpl);
  ASSERT r.created, 'template booked';
  msg := r.message_id;
  ASSERT (SELECT type = 'template' AND status = 'sending' AND payload->'template'->>'name' = 'rueckmeldung'
            FROM public.whatsapp_messages WHERE id = msg), 'stored as template';
  ASSERT (SELECT last_message_type = 'template' AND last_message_preview = 'Hallo Erika'
            FROM public.whatsapp_conversations WHERE id = conv), 'chat list preview';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_jobs WHERE message_id = msg), 'no worker job';

  -- Same client_id: no second message.
  SELECT * INTO r FROM public.whatsapp_begin_template_send(pg_temp.c('co'), conv, pg_temp.c('user'), pg_temp.c('cid2'),
    'Hallo Erika', tpl);
  ASSERT NOT r.created AND r.message_id = msg, 'idempotent';

  -- A failed template can be retried outside the window, still without a job.
  PERFORM public.whatsapp_finish_send(msg, 'failed', NULL, 131000, 'x');
  SELECT * INTO r FROM public.whatsapp_retry_send(pg_temp.c('co'), msg, pg_temp.c('user'));
  ASSERT r.started AND r.type = 'template', 'retry started';
  ASSERT NOT EXISTS (SELECT 1 FROM public.whatsapp_jobs WHERE message_id = msg), 'still no job';

  -- Another company cannot book into this chat; empty text or no template is refused.
  BEGIN
    PERFORM public.whatsapp_begin_template_send(pg_temp.c('co_b'), conv, pg_temp.c('user'), pg_temp.c('cid3'), 'x', tpl);
    RAISE EXCEPTION 'foreign company';
  EXCEPTION WHEN no_data_found THEN NULL;
  END;
  BEGIN
    PERFORM public.whatsapp_begin_template_send(pg_temp.c('co'), conv, pg_temp.c('user'), pg_temp.c('cid3'), ' ', tpl);
    RAISE EXCEPTION 'empty body';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
END $$;

ROLLBACK;
