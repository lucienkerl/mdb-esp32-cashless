-- ============================================================================
-- WhatsApp conversations in the operator inbox (official WhatsApp Cloud API).
--
--   whatsapp_channels        one row per connected business phone number
--   whatsapp_secrets         its credentials, service role only
--   whatsapp_conversations   one row per customer and channel
--   whatsapp_messages        both directions
--   whatsapp_jobs            media downloads/uploads for the media worker
--   whatsapp_file_deletions  files whose message is gone
--   whatsapp_early_statuses  delivery statuses that overtook our own send
--   whatsapp_presence        who in the team has a chat open or is typing
--
-- Members read their company's rows through RLS; every write goes through the
-- edge functions (service role) or the member RPCs at the end of this file.
-- Opt-in: nothing happens for a company without a channel.
--
-- Meta may deliver webhooks twice, batched and out of order, and may leave out
-- the phone number (users with a username). Hence: unique message ids, a
-- status ranking instead of last-write-wins, and two customer identifiers —
-- wa_user_id (business-scoped user id, always sent) and wa_id (phone number,
-- when known).
-- ============================================================================

-- ─── 1. Tables ──────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.whatsapp_channels (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id           uuid        NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  phone_number_id      text        NOT NULL UNIQUE CHECK (phone_number_id ~ '^[0-9]{1,32}$'),
  waba_id              text        NOT NULL CHECK (waba_id ~ '^[0-9]{1,32}$'),
  display_phone_number text,
  verified_name        text,
  enabled              boolean     NOT NULL DEFAULT false,
  retention_days       int         NOT NULL DEFAULT 365 CHECK (retention_days BETWEEN 1 AND 3650),
  -- What each company decides for itself.
  send_read_receipts   boolean     NOT NULL DEFAULT true,
  push_preview         boolean     NOT NULL DEFAULT true,
  auto_assign_machine  boolean     NOT NULL DEFAULT true,
  last_webhook_at      timestamptz,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS whatsapp_channels_company_idx ON public.whatsapp_channels (company_id);

CREATE TABLE IF NOT EXISTS public.whatsapp_secrets (
  channel_id       uuid PRIMARY KEY REFERENCES public.whatsapp_channels(id) ON DELETE CASCADE,
  access_token     text NOT NULL,
  app_secret       text NOT NULL,
  verify_token     text NOT NULL,
  token_expires_at timestamptz,
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.whatsapp_conversations (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id           uuid        NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  channel_id           uuid        NOT NULL REFERENCES public.whatsapp_channels(id) ON DELETE CASCADE,
  wa_user_id           text,
  wa_id                text,
  username             text,
  profile_name         text,
  custom_name          text        CHECK (length(custom_name) <= 200),
  machine_id           uuid        REFERENCES public."vendingMachine"(id) ON DELETE SET NULL,
  status               text        NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done')),
  unread_count         int         NOT NULL DEFAULT 0 CHECK (unread_count >= 0),
  last_message_at      timestamptz,
  last_message_preview text,
  last_message_type    text,
  last_message_direction text      CHECK (last_message_direction IN ('in', 'out')),
  -- Opens the 24 h customer service window.
  last_inbound_at      timestamptz,
  created_at           timestamptz NOT NULL DEFAULT now(),
  CHECK (wa_user_id IS NOT NULL OR wa_id IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS whatsapp_conversations_user_uniq
  ON public.whatsapp_conversations (channel_id, wa_user_id) WHERE wa_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS whatsapp_conversations_phone_uniq
  ON public.whatsapp_conversations (channel_id, wa_id) WHERE wa_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS whatsapp_conversations_list_idx
  ON public.whatsapp_conversations (company_id, last_message_at DESC);
CREATE INDEX IF NOT EXISTS whatsapp_conversations_machine_idx
  ON public.whatsapp_conversations (machine_id) WHERE machine_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.whatsapp_messages (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id      uuid        NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  channel_id      uuid        NOT NULL REFERENCES public.whatsapp_channels(id) ON DELETE CASCADE,
  conversation_id uuid        NOT NULL REFERENCES public.whatsapp_conversations(id) ON DELETE CASCADE,
  wamid           text,
  -- Chosen by the client; a retried send with the same id never sends twice.
  client_id       uuid,
  direction       text        NOT NULL CHECK (direction IN ('in', 'out')),
  type            text        NOT NULL CHECK (type IN (
                                'text', 'image', 'video', 'audio', 'voice', 'document', 'sticker',
                                'location', 'contacts', 'unsupported')),
  body            text,
  reply_to_wamid  text,
  reaction_in     text,
  reaction_out    text,
  media_id        text,
  media_path      text,
  playback_path   text,
  thumb_path      text,
  mime_type       text,
  file_name       text,
  file_size       bigint,
  duration_ms     int,
  media_status    text        CHECK (media_status IN ('pending', 'ready', 'failed')),
  -- Outgoing only. 'unknown': Meta never answered, so it may have been sent.
  status          text        CHECK (status IN (
                                'sending', 'sent', 'delivered', 'read', 'played', 'failed', 'unknown')),
  error_code      int,
  error_text      text,
  sent_by         uuid        REFERENCES auth.users(id) ON DELETE SET NULL,
  -- Incoming only: when someone in the team saw it.
  read_at         timestamptz,
  wa_timestamp    timestamptz NOT NULL DEFAULT now(),
  payload         jsonb,
  created_at      timestamptz NOT NULL DEFAULT now(),
  CHECK ((direction = 'out') = (status IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS whatsapp_messages_wamid_uniq
  ON public.whatsapp_messages (channel_id, wamid) WHERE wamid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS whatsapp_messages_client_uniq
  ON public.whatsapp_messages (company_id, client_id) WHERE client_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS whatsapp_messages_chat_idx
  ON public.whatsapp_messages (conversation_id, wa_timestamp DESC, id);
CREATE INDEX IF NOT EXISTS whatsapp_messages_unread_idx
  ON public.whatsapp_messages (conversation_id) WHERE direction = 'in' AND read_at IS NULL;

CREATE TABLE IF NOT EXISTS public.whatsapp_jobs (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id      uuid        NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  message_id      uuid        NOT NULL REFERENCES public.whatsapp_messages(id) ON DELETE CASCADE,
  kind            text        NOT NULL CHECK (kind IN ('download', 'send')),
  attempts        int         NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  locked_until    timestamptz,
  -- Set right before Meta is asked to deliver. A job that comes back with this
  -- set may already have been delivered and must not be sent again.
  handed_over_at  timestamptz,
  last_error      text,
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (message_id, kind)
);
CREATE INDEX IF NOT EXISTS whatsapp_jobs_due_idx ON public.whatsapp_jobs (next_attempt_at);

CREATE TABLE IF NOT EXISTS public.whatsapp_early_statuses (
  channel_id uuid        NOT NULL REFERENCES public.whatsapp_channels(id) ON DELETE CASCADE,
  wamid      text        NOT NULL,
  status     text        NOT NULL,
  error_code int,
  error_text text,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (channel_id, wamid, status)
);
CREATE INDEX IF NOT EXISTS whatsapp_early_statuses_age_idx ON public.whatsapp_early_statuses (created_at);

-- Files whose message is gone. The media worker deletes them through the
-- Storage API. No foreign keys: must survive the deletion of the company.
CREATE TABLE IF NOT EXISTS public.whatsapp_file_deletions (
  path       text        PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- One row per person and chat, refreshed by a heartbeat. 'left' instead of a
-- delete: realtime cannot filter deletes by company.
CREATE TABLE IF NOT EXISTS public.whatsapp_presence (
  conversation_id uuid        NOT NULL REFERENCES public.whatsapp_conversations(id) ON DELETE CASCADE,
  user_id         uuid        NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  company_id      uuid        NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  name            text        NOT NULL,
  state           text        NOT NULL CHECK (state IN ('viewing', 'typing', 'left')),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (conversation_id, user_id)
);
CREATE INDEX IF NOT EXISTS whatsapp_presence_company_idx ON public.whatsapp_presence (company_id, updated_at);

-- ─── 2. Access ──────────────────────────────────────────────────────────────

ALTER TABLE public.whatsapp_channels       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_secrets        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_conversations  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_messages       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_jobs           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_early_statuses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_file_deletions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.whatsapp_presence       ENABLE ROW LEVEL SECURITY;

-- Default privileges of the Supabase roles would grant everything.
REVOKE ALL ON public.whatsapp_channels, public.whatsapp_secrets, public.whatsapp_conversations,
              public.whatsapp_messages, public.whatsapp_jobs, public.whatsapp_early_statuses,
              public.whatsapp_file_deletions, public.whatsapp_presence
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.whatsapp_channels, public.whatsapp_conversations, public.whatsapp_messages,
                public.whatsapp_presence
  TO authenticated;
GRANT ALL ON public.whatsapp_channels, public.whatsapp_secrets, public.whatsapp_conversations,
             public.whatsapp_messages, public.whatsapp_jobs, public.whatsapp_early_statuses,
              public.whatsapp_file_deletions, public.whatsapp_presence
  TO service_role;

DROP POLICY IF EXISTS whatsapp_channels_select ON public.whatsapp_channels;
CREATE POLICY whatsapp_channels_select ON public.whatsapp_channels
  FOR SELECT TO authenticated USING (company_id = (SELECT public.my_company_id()));

DROP POLICY IF EXISTS whatsapp_conversations_select ON public.whatsapp_conversations;
CREATE POLICY whatsapp_conversations_select ON public.whatsapp_conversations
  FOR SELECT TO authenticated USING (company_id = (SELECT public.my_company_id()));

DROP POLICY IF EXISTS whatsapp_messages_select ON public.whatsapp_messages;
CREATE POLICY whatsapp_messages_select ON public.whatsapp_messages
  FOR SELECT TO authenticated USING (company_id = (SELECT public.my_company_id()));

DROP POLICY IF EXISTS whatsapp_presence_select ON public.whatsapp_presence;
CREATE POLICY whatsapp_presence_select ON public.whatsapp_presence
  FOR SELECT TO authenticated USING (company_id = (SELECT public.my_company_id()));

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['whatsapp_conversations', 'whatsapp_messages', 'whatsapp_presence'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
       WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t
    ) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;

-- Private bucket. First folder = company id:
--   {company_id}/{message_id}/...           written by the media worker
--   {company_id}/outgoing/{client_id}/...   uploaded by members before sending
INSERT INTO storage.buckets (id, name, public, file_size_limit)
VALUES ('whatsapp-media', 'whatsapp-media', false, 104857600)  -- 100 MiB, Meta's maximum
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS whatsapp_media_select ON storage.objects;
CREATE POLICY whatsapp_media_select ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'whatsapp-media'
         AND (storage.foldername(name))[1] = (SELECT public.my_company_id())::text);

DROP POLICY IF EXISTS whatsapp_media_insert ON storage.objects;
CREATE POLICY whatsapp_media_insert ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'whatsapp-media'
              AND (storage.foldername(name))[1] = (SELECT public.my_company_id())::text
              AND (storage.foldername(name))[2] = 'outgoing');

-- ─── 3. Internal helpers ────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.whatsapp_status_rank(p_status text)
RETURNS int LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_status
    WHEN 'unknown' THEN 0 WHEN 'sending' THEN 1 WHEN 'sent' THEN 2
    WHEN 'delivered' THEN 3 WHEN 'read' THEN 4 WHEN 'played' THEN 5
    ELSE NULL END
$$;

-- The machine a message talks about. The printed posters prefill "... problem
-- with <machine name>". Longest name wins if it contains every other match;
-- two unrelated names are ambiguous and give NULL.
CREATE OR REPLACE FUNCTION public.whatsapp_match_machine(p_company_id uuid, p_text text)
RETURNS uuid LANGUAGE sql STABLE SET search_path = '' AS $$
  WITH hits AS (
    SELECT m.id, lower(btrim(m.name)) AS name
      FROM public."vendingMachine" m
     WHERE m.company = p_company_id
       AND length(btrim(m.name)) >= 3
       AND p_text ~* ('(^|[^[:alnum:]])'
             || regexp_replace(btrim(m.name), '([^[:alnum:][:space:]])', '\\\1', 'g')
             || '($|[^[:alnum:]])')
  ), best AS (
    SELECT id, name FROM hits ORDER BY length(name) DESC, id LIMIT 1
  )
  SELECT b.id FROM best b
   WHERE NOT EXISTS (
     SELECT 1 FROM hits h
      WHERE h.id <> b.id AND (h.name = b.name OR position(h.name IN b.name) = 0))
$$;

-- Moves everything of p_drop into p_keep (same customer, two identifiers).
CREATE OR REPLACE FUNCTION public.whatsapp_merge_conversations(p_keep uuid, p_drop uuid)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE d public.whatsapp_conversations;
BEGIN
  SELECT * INTO d FROM public.whatsapp_conversations WHERE id = p_drop;
  IF NOT FOUND OR p_keep = p_drop THEN RETURN; END IF;

  UPDATE public.whatsapp_messages SET conversation_id = p_keep WHERE conversation_id = p_drop;
  DELETE FROM public.whatsapp_conversations WHERE id = p_drop;
  UPDATE public.whatsapp_conversations k SET
    wa_id        = coalesce(k.wa_id, d.wa_id),
    wa_user_id   = coalesce(k.wa_user_id, d.wa_user_id),
    username     = coalesce(k.username, d.username),
    profile_name = coalesce(k.profile_name, d.profile_name),
    custom_name  = coalesce(k.custom_name, d.custom_name),
    machine_id   = coalesce(k.machine_id, d.machine_id),
    status       = CASE WHEN 'open' IN (k.status, d.status) THEN 'open' ELSE 'done' END,
    unread_count = k.unread_count + d.unread_count,
    last_inbound_at = greatest(k.last_inbound_at, d.last_inbound_at),
    last_message_preview   = CASE WHEN d.last_message_at > coalesce(k.last_message_at, '-infinity') THEN d.last_message_preview   ELSE k.last_message_preview END,
    last_message_type      = CASE WHEN d.last_message_at > coalesce(k.last_message_at, '-infinity') THEN d.last_message_type      ELSE k.last_message_type END,
    last_message_direction = CASE WHEN d.last_message_at > coalesce(k.last_message_at, '-infinity') THEN d.last_message_direction ELSE k.last_message_direction END,
    last_message_at        = greatest(k.last_message_at, d.last_message_at)
  WHERE k.id = p_keep;
END $$;

-- Finds or creates the customer's conversation. The caller holds the lock on
-- the channel row, so two webhooks cannot create the same customer twice.
CREATE OR REPLACE FUNCTION public.whatsapp_resolve_conversation(
  p_company_id uuid, p_channel_id uuid, p_wa_user_id text, p_wa_id text
)
RETURNS uuid LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_by_user  uuid;
  v_by_phone uuid;
  v_phone_user text;
BEGIN
  IF p_wa_user_id IS NOT NULL THEN
    SELECT id INTO v_by_user FROM public.whatsapp_conversations
     WHERE channel_id = p_channel_id AND wa_user_id = p_wa_user_id;
  END IF;
  IF p_wa_id IS NOT NULL THEN
    SELECT id, wa_user_id INTO v_by_phone, v_phone_user FROM public.whatsapp_conversations
     WHERE channel_id = p_channel_id AND wa_id = p_wa_id;
  END IF;

  -- Same number, different person: the user id changes with the number, so the
  -- number was handed to someone else. Never show them the old chat.
  IF v_by_phone IS NOT NULL AND p_wa_user_id IS NOT NULL
     AND v_phone_user IS NOT NULL AND v_phone_user <> p_wa_user_id THEN
    UPDATE public.whatsapp_conversations SET wa_id = NULL WHERE id = v_by_phone;
    v_by_phone := NULL;
  END IF;

  IF v_by_user IS NOT NULL AND v_by_phone IS NOT NULL AND v_by_user <> v_by_phone THEN
    PERFORM public.whatsapp_merge_conversations(v_by_user, v_by_phone);
  END IF;

  v_by_user := coalesce(v_by_user, v_by_phone);
  IF v_by_user IS NULL THEN
    INSERT INTO public.whatsapp_conversations (company_id, channel_id, wa_user_id, wa_id)
    VALUES (p_company_id, p_channel_id, p_wa_user_id, p_wa_id)
    RETURNING id INTO v_by_user;
  ELSE
    UPDATE public.whatsapp_conversations SET
      wa_user_id = coalesce(p_wa_user_id, wa_user_id),
      wa_id      = coalesce(p_wa_id, wa_id)
    WHERE id = v_by_user
      AND (wa_user_id, wa_id) IS DISTINCT FROM (coalesce(p_wa_user_id, wa_user_id), coalesce(p_wa_id, wa_id));
  END IF;
  RETURN v_by_user;
END $$;

-- ─── 4. Service role: webhook ───────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.whatsapp_ingest_message(
  p_channel_id   uuid,
  p_wamid        text,
  p_type         text,
  p_timestamp    timestamptz,
  p_wa_user_id   text  DEFAULT NULL,
  p_wa_id        text  DEFAULT NULL,
  p_username     text  DEFAULT NULL,
  p_profile_name text  DEFAULT NULL,
  p_body         text  DEFAULT NULL,
  p_reply_to     text  DEFAULT NULL,
  p_media_id     text  DEFAULT NULL,
  p_mime_type    text  DEFAULT NULL,
  p_file_name    text  DEFAULT NULL,
  p_payload      jsonb DEFAULT NULL
)
RETURNS TABLE (message_id uuid, conversation_id uuid, inserted boolean, display_name text)
LANGUAGE plpgsql SET search_path = '' AS $$
#variable_conflict use_column
DECLARE
  v_company uuid;
  v_assign  boolean;
  v_conv    uuid;
  v_msg     uuid;
  -- A wrong clock must not pin a chat to the top or keep the window open.
  v_at      timestamptz := least(coalesce(p_timestamp, now()), now());
BEGIN
  SELECT c.company_id, c.auto_assign_machine INTO v_company, v_assign FROM public.whatsapp_channels c
   WHERE c.id = p_channel_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'unknown channel' USING ERRCODE = 'P0002'; END IF;

  SELECT m.id, m.conversation_id INTO v_msg, v_conv FROM public.whatsapp_messages m
   WHERE m.channel_id = p_channel_id AND m.wamid = p_wamid;
  IF FOUND THEN
    RETURN QUERY SELECT v_msg, v_conv, false, NULL::text;
    RETURN;
  END IF;

  v_conv := public.whatsapp_resolve_conversation(v_company, p_channel_id, p_wa_user_id, p_wa_id);

  INSERT INTO public.whatsapp_messages
    (company_id, channel_id, conversation_id, wamid, direction, type, body, reply_to_wamid,
     media_id, mime_type, file_name, media_status, wa_timestamp, payload)
  VALUES
    (v_company, p_channel_id, v_conv, p_wamid, 'in', p_type, p_body, p_reply_to,
     p_media_id, p_mime_type, p_file_name,
     CASE WHEN p_media_id IS NOT NULL THEN 'pending' END, v_at, p_payload)
  RETURNING id INTO v_msg;

  IF p_media_id IS NOT NULL THEN
    INSERT INTO public.whatsapp_jobs (company_id, message_id, kind) VALUES (v_company, v_msg, 'download');
  END IF;

  UPDATE public.whatsapp_conversations c SET
    username     = coalesce(p_username, c.username),
    profile_name = coalesce(p_profile_name, c.profile_name),
    machine_id   = coalesce(c.machine_id, CASE WHEN v_assign THEN public.whatsapp_match_machine(v_company, p_body) END),
    status       = 'open',
    unread_count = c.unread_count + 1,
    last_inbound_at = greatest(c.last_inbound_at, v_at),
    last_message_preview   = CASE WHEN v_at >= coalesce(c.last_message_at, '-infinity') THEN left(coalesce(p_body, p_file_name), 200) ELSE c.last_message_preview END,
    last_message_type      = CASE WHEN v_at >= coalesce(c.last_message_at, '-infinity') THEN p_type ELSE c.last_message_type END,
    last_message_direction = CASE WHEN v_at >= coalesce(c.last_message_at, '-infinity') THEN 'in' ELSE c.last_message_direction END,
    last_message_at        = greatest(c.last_message_at, v_at)
  WHERE c.id = v_conv;

  RETURN QUERY
    SELECT v_msg, v_conv, true,
           coalesce(c.custom_name, c.profile_name, '@' || c.username, '+' || c.wa_id)
      FROM public.whatsapp_conversations c WHERE c.id = v_conv;
END $$;

-- The customer reacted to one of our messages (NULL = reaction removed).
CREATE OR REPLACE FUNCTION public.whatsapp_ingest_reaction(
  p_channel_id uuid, p_target_wamid text, p_emoji text, p_timestamp timestamptz
)
RETURNS boolean LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE v_conv uuid;
BEGIN
  UPDATE public.whatsapp_messages SET reaction_in = nullif(p_emoji, '')
   WHERE channel_id = p_channel_id AND wamid = p_target_wamid
  RETURNING conversation_id INTO v_conv;
  IF v_conv IS NULL THEN RETURN false; END IF;
  UPDATE public.whatsapp_conversations
     SET last_inbound_at = greatest(last_inbound_at, least(coalesce(p_timestamp, now()), now()))
   WHERE id = v_conv;
  RETURN true;
END $$;

-- Applies a delivery status without ever moving backwards. 'failed' only
-- counts while nothing proves delivery, and a late 'sent' cannot undo it.
-- A status for a message we do not know (yet) is parked for
-- whatsapp_finish_send: Meta's webhook can be faster than our own bookkeeping.
CREATE OR REPLACE FUNCTION public.whatsapp_apply_status(
  p_channel_id uuid, p_wamid text, p_status text,
  p_error_code int DEFAULT NULL, p_error_text text DEFAULT NULL
)
RETURNS boolean LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_id      uuid;
  v_current text;
  v_apply   boolean;
BEGIN
  IF p_status <> 'failed' AND public.whatsapp_status_rank(p_status) IS NULL THEN
    RETURN false;  -- a status Meta added later
  END IF;

  -- Serialises with whatsapp_finish_send (parking vs. picking up).
  PERFORM pg_advisory_xact_lock(hashtextextended(p_wamid, 0));

  SELECT id, status INTO v_id, v_current FROM public.whatsapp_messages
   WHERE channel_id = p_channel_id AND wamid = p_wamid AND direction = 'out'
   FOR UPDATE;
  IF v_id IS NULL THEN
    DELETE FROM public.whatsapp_early_statuses WHERE created_at < now() - interval '1 day';
    INSERT INTO public.whatsapp_early_statuses (channel_id, wamid, status, error_code, error_text)
    VALUES (p_channel_id, p_wamid, p_status, p_error_code, p_error_text)
    ON CONFLICT DO NOTHING;
    RETURN false;
  END IF;

  v_apply := CASE
    WHEN p_status = 'failed'  THEN public.whatsapp_status_rank(v_current) < 3
    WHEN v_current = 'failed' THEN public.whatsapp_status_rank(p_status) >= 3
    ELSE public.whatsapp_status_rank(p_status) > public.whatsapp_status_rank(v_current)
  END;
  IF NOT coalesce(v_apply, false) THEN RETURN false; END IF;

  UPDATE public.whatsapp_messages SET
    status     = p_status,
    error_code = CASE WHEN p_status = 'failed' THEN p_error_code END,
    error_text = CASE WHEN p_status = 'failed' THEN p_error_text END
  WHERE id = v_id;
  RETURN true;
END $$;

-- The customer changed their number and with it their user id: keep one chat.
CREATE OR REPLACE FUNCTION public.whatsapp_change_user(
  p_channel_id uuid, p_previous_user_id text, p_previous_wa_id text,
  p_new_user_id text, p_new_wa_id text
)
RETURNS boolean LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_old uuid;
  v_new uuid;
BEGIN
  IF p_new_user_id IS NULL AND p_new_wa_id IS NULL THEN RETURN false; END IF;
  PERFORM 1 FROM public.whatsapp_channels WHERE id = p_channel_id FOR UPDATE;

  SELECT id INTO v_old FROM public.whatsapp_conversations
   WHERE channel_id = p_channel_id
     AND (wa_user_id = p_previous_user_id
          OR (p_previous_user_id IS NULL AND wa_id = p_previous_wa_id))
   LIMIT 1;
  IF v_old IS NULL THEN RETURN false; END IF;

  -- The customer may already have written with the new identity.
  FOR v_new IN
    SELECT id FROM public.whatsapp_conversations
     WHERE channel_id = p_channel_id AND id <> v_old
       AND (wa_user_id = p_new_user_id OR wa_id = p_new_wa_id)
  LOOP
    PERFORM public.whatsapp_merge_conversations(v_old, v_new);
  END LOOP;

  UPDATE public.whatsapp_conversations SET
    wa_user_id = coalesce(p_new_user_id, wa_user_id),
    wa_id      = coalesce(p_new_wa_id, wa_id)
  WHERE id = v_old;
  RETURN true;
END $$;

-- ─── 5. Service role: sending ───────────────────────────────────────────────

-- Free-form messages are only allowed for 24 h after the customer's last one.
CREATE OR REPLACE FUNCTION public.whatsapp_assert_window(p_last_inbound_at timestamptz)
RETURNS void LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
  IF p_last_inbound_at IS NULL OR p_last_inbound_at <= now() - interval '24 hours' THEN
    RAISE EXCEPTION 'window_closed' USING ERRCODE = 'P0001';
  END IF;
END $$;

-- Books an outgoing message before Meta is called. created = false: this
-- client_id was already used, the caller must not send again. Text is sent by
-- the caller, media by the worker (job 'send').
CREATE OR REPLACE FUNCTION public.whatsapp_begin_send(
  p_company_id uuid, p_conversation_id uuid, p_user_id uuid, p_client_id uuid,
  p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_type text DEFAULT 'text', p_media_path text DEFAULT NULL,
  p_mime_type text DEFAULT NULL, p_file_name text DEFAULT NULL,
  p_seen_message_id uuid DEFAULT NULL
)
RETURNS TABLE (message_id uuid, created boolean, reply_to_wamid text)
LANGUAGE plpgsql SET search_path = '' AS $$
#variable_conflict use_column
DECLARE
  c       public.whatsapp_conversations;
  v_id    uuid;
  v_reply text;
  v_size  bigint;
BEGIN
  SELECT * INTO c FROM public.whatsapp_conversations
   WHERE id = p_conversation_id AND company_id = p_company_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'conversation_not_found' USING ERRCODE = 'P0002'; END IF;

  SELECT m.id, m.reply_to_wamid INTO v_id, v_reply FROM public.whatsapp_messages m
   WHERE m.company_id = p_company_id AND m.client_id = p_client_id;
  IF FOUND THEN
    RETURN QUERY SELECT v_id, false, v_reply;
    RETURN;
  END IF;

  PERFORM public.whatsapp_assert_window(c.last_inbound_at);

  -- A colleague answered after this person began to write: ask before the
  -- customer gets two replies. The row lock above makes two simultaneous sends
  -- take turns, so the second one always sees the first.
  IF p_seen_message_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.whatsapp_messages seen
      JOIN public.whatsapp_messages m ON m.conversation_id = seen.conversation_id AND m.created_at > seen.created_at
     WHERE seen.id = p_seen_message_id AND seen.conversation_id = c.id
       AND m.direction = 'out' AND m.status <> 'failed' AND m.sent_by IS DISTINCT FROM p_user_id
  ) THEN
    RAISE EXCEPTION 'newer_reply' USING ERRCODE = 'P0001';
  END IF;

  IF p_type <> 'text' THEN
    IF p_type NOT IN ('image', 'video', 'voice', 'document') THEN
      RAISE EXCEPTION 'invalid_type' USING ERRCODE = '22023';
    END IF;
    -- Only a file this company uploaded for exactly this message. A plain file
    -- name at the end: ".." would lead the worker into another company's folder.
    IF NOT starts_with(coalesce(p_media_path, ''), p_company_id || '/outgoing/' || p_client_id || '/')
       OR split_part(p_media_path, '/', 4) IN ('', '.', '..')
       OR array_length(string_to_array(p_media_path, '/'), 1) <> 4 THEN
      RAISE EXCEPTION 'file_not_found' USING ERRCODE = 'P0002';
    END IF;
    SELECT (o.metadata->>'size')::bigint INTO v_size FROM storage.objects o
     WHERE o.bucket_id = 'whatsapp-media' AND o.name = p_media_path;
    IF NOT FOUND THEN RAISE EXCEPTION 'file_not_found' USING ERRCODE = 'P0002'; END IF;
  END IF;

  IF p_reply_to_message_id IS NOT NULL THEN
    SELECT m.wamid INTO v_reply FROM public.whatsapp_messages m
     WHERE m.id = p_reply_to_message_id AND m.conversation_id = c.id;
    IF v_reply IS NULL THEN RAISE EXCEPTION 'reply_target_not_found' USING ERRCODE = 'P0002'; END IF;
  END IF;

  INSERT INTO public.whatsapp_messages
    (company_id, channel_id, conversation_id, client_id, direction, type, body,
     reply_to_wamid, status, sent_by, media_path, media_status, mime_type, file_name, file_size)
  VALUES
    (p_company_id, c.channel_id, c.id, p_client_id, 'out', p_type, p_body,
     v_reply, 'sending', p_user_id, p_media_path, CASE WHEN p_type <> 'text' THEN 'pending' END,
     p_mime_type, p_file_name, v_size)
  RETURNING id INTO v_id;

  IF p_type <> 'text' THEN
    INSERT INTO public.whatsapp_jobs (company_id, message_id, kind) VALUES (p_company_id, v_id, 'send');
  END IF;

  UPDATE public.whatsapp_conversations SET
    last_message_at = now(), last_message_preview = left(coalesce(p_body, p_file_name), 200),
    last_message_type = p_type, last_message_direction = 'out'
  WHERE id = c.id;

  RETURN QUERY SELECT v_id, true, v_reply;
END $$;

-- "Send again" on a failed or unclear message. Only one of several parallel
-- taps gets started = true.
CREATE OR REPLACE FUNCTION public.whatsapp_retry_send(
  p_company_id uuid, p_message_id uuid, p_user_id uuid DEFAULT NULL, p_seen_message_id uuid DEFAULT NULL
)
RETURNS TABLE (started boolean, conversation_id uuid, type text, body text, reply_to_wamid text)
LANGUAGE plpgsql SET search_path = '' AS $$
#variable_conflict use_column
DECLARE
  m      public.whatsapp_messages;
  v_conv uuid;
BEGIN
  -- Same lock and order as whatsapp_begin_send, so the two take turns.
  SELECT c.id INTO v_conv FROM public.whatsapp_conversations c
   WHERE c.company_id = p_company_id
     AND c.id = (SELECT x.conversation_id FROM public.whatsapp_messages x WHERE x.id = p_message_id) FOR UPDATE;
  SELECT * INTO m FROM public.whatsapp_messages
   WHERE id = p_message_id AND company_id = p_company_id AND direction = 'out' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'message_not_found' USING ERRCODE = 'P0002'; END IF;

  IF m.status IN ('failed', 'unknown') THEN
    PERFORM public.whatsapp_assert_window(
      (SELECT last_inbound_at FROM public.whatsapp_conversations WHERE id = m.conversation_id));
    IF p_seen_message_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.whatsapp_messages seen
        JOIN public.whatsapp_messages o ON o.conversation_id = seen.conversation_id AND o.created_at > seen.created_at
       WHERE seen.id = p_seen_message_id AND seen.conversation_id = v_conv
         AND o.direction = 'out' AND o.status <> 'failed' AND o.sent_by IS DISTINCT FROM p_user_id
    ) THEN
      RAISE EXCEPTION 'newer_reply' USING ERRCODE = 'P0001';
    END IF;
    -- created_at restarts the clock whatsapp_housekeeping measures against.
    UPDATE public.whatsapp_messages SET status = 'sending', wamid = NULL, error_code = NULL,
      error_text = NULL, wa_timestamp = now(), created_at = now() WHERE id = m.id;
    IF m.type <> 'text' THEN
      INSERT INTO public.whatsapp_jobs (company_id, message_id, kind) VALUES (p_company_id, m.id, 'send')
      ON CONFLICT (message_id, kind) DO UPDATE
        SET attempts = 0, next_attempt_at = now(), locked_until = NULL, handed_over_at = NULL, last_error = NULL;
    END IF;
    RETURN QUERY SELECT true, m.conversation_id, m.type, m.body, m.reply_to_wamid;
  ELSE
    RETURN QUERY SELECT false, m.conversation_id, m.type, m.body, m.reply_to_wamid;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.whatsapp_finish_send(
  p_message_id uuid, p_status text, p_wamid text DEFAULT NULL,
  p_error_code int DEFAULT NULL, p_error_text text DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_channel uuid;
  s record;
BEGIN
  IF p_status NOT IN ('sent', 'failed', 'unknown') THEN
    RAISE EXCEPTION 'invalid status %', p_status USING ERRCODE = '22023';
  END IF;
  IF p_wamid IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_wamid, 0));
  END IF;

  UPDATE public.whatsapp_messages SET
    status = p_status, wamid = coalesce(p_wamid, wamid),
    error_code = p_error_code, error_text = p_error_text
  WHERE id = p_message_id AND direction = 'out' AND status = 'sending'
  RETURNING channel_id INTO v_channel;

  IF v_channel IS NOT NULL AND p_wamid IS NOT NULL THEN
    FOR s IN
      DELETE FROM public.whatsapp_early_statuses
       WHERE channel_id = v_channel AND wamid = p_wamid RETURNING *
    LOOP
      PERFORM public.whatsapp_apply_status(v_channel, p_wamid, s.status, s.error_code, s.error_text);
    END LOOP;
  END IF;
END $$;

-- Hands due media jobs to a worker. Several companies share one worker, so
-- they take turns and none may occupy more than p_per_company slots: a flood of
-- videos at one company never holds up the voice message at another. A crashed
-- worker's jobs come back when the lock expires.
CREATE OR REPLACE FUNCTION public.whatsapp_claim_jobs(
  p_limit int DEFAULT 2, p_per_company int DEFAULT 1, p_lock_seconds int DEFAULT 900
)
RETURNS SETOF public.whatsapp_jobs LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  -- One claim at a time, otherwise two workers could each fill the limit.
  PERFORM pg_advisory_xact_lock(hashtextextended('whatsapp_claim_jobs', 0));
  RETURN QUERY
  WITH busy AS (
    SELECT company_id, count(*) AS n FROM public.whatsapp_jobs WHERE locked_until > now() GROUP BY company_id
  ), due AS (
    SELECT j.id, j.next_attempt_at,
           row_number() OVER (PARTITION BY j.company_id ORDER BY j.next_attempt_at, j.id)
             + coalesce(b.n, 0) AS slot
      FROM public.whatsapp_jobs j LEFT JOIN busy b USING (company_id)
     WHERE j.next_attempt_at <= now() AND (j.locked_until IS NULL OR j.locked_until <= now())
  )
  UPDATE public.whatsapp_jobs j SET
    attempts = j.attempts + 1,
    locked_until = now() + make_interval(secs => p_lock_seconds)
  WHERE j.id IN (SELECT id FROM due WHERE slot <= p_per_company ORDER BY slot, next_attempt_at LIMIT p_limit)
  RETURNING j.*;
END $$;

-- Bytes of WhatsApp media a company has stored (for the server's limit).
CREATE OR REPLACE FUNCTION public.whatsapp_storage_bytes(p_company_id uuid)
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum((o.metadata->>'size')::bigint), 0)::bigint FROM storage.objects o
   WHERE o.bucket_id = 'whatsapp-media' AND o.name LIKE p_company_id::text || '/%'
$$;

CREATE OR REPLACE FUNCTION public.whatsapp_queue_file_deletion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO public.whatsapp_file_deletions (path)
  SELECT DISTINCT p FROM unnest(ARRAY[OLD.media_path, OLD.playback_path, OLD.thumb_path]) p WHERE p IS NOT NULL
  ON CONFLICT DO NOTHING;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS whatsapp_messages_files ON public.whatsapp_messages;
CREATE TRIGGER whatsapp_messages_files AFTER DELETE ON public.whatsapp_messages
  FOR EACH ROW EXECUTE FUNCTION public.whatsapp_queue_file_deletion();

-- Called by the worker every minute: sends whose process died, parked
-- statuses nobody picked up, uploads that never became a message.
CREATE OR REPLACE FUNCTION public.whatsapp_housekeeping()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.whatsapp_messages m SET status = 'unknown'
   WHERE m.status = 'sending' AND m.created_at < now() - interval '2 minutes'
     AND NOT EXISTS (SELECT 1 FROM public.whatsapp_jobs j WHERE j.message_id = m.id);
  DELETE FROM public.whatsapp_early_statuses WHERE created_at < now() - interval '1 day';
  DELETE FROM public.whatsapp_presence WHERE updated_at < now() - interval '1 day';
  INSERT INTO public.whatsapp_file_deletions (path)
  SELECT o.name FROM storage.objects o
   WHERE o.bucket_id = 'whatsapp-media' AND o.created_at < now() - interval '1 day'
     AND split_part(o.name, '/', 2) = 'outgoing'
     AND NOT EXISTS (SELECT 1 FROM public.whatsapp_messages m
                      WHERE o.name IN (m.media_path, m.playback_path, m.thumb_path)
                        AND m.company_id::text = split_part(o.name, '/', 1))
   LIMIT 500
  ON CONFLICT DO NOTHING;
END $$;

-- Daily: deletes what is older than the channel's retention period. The
-- trigger above queues the files.
CREATE OR REPLACE FUNCTION public.whatsapp_purge()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  DELETE FROM public.whatsapp_messages m USING public.whatsapp_channels c
   WHERE c.id = m.channel_id AND m.wa_timestamp < now() - make_interval(days => c.retention_days);
  DELETE FROM public.whatsapp_conversations v USING public.whatsapp_channels c
   WHERE c.id = v.channel_id
     AND coalesce(v.last_message_at, v.created_at) < now() - make_interval(days => c.retention_days)
     AND NOT EXISTS (SELECT 1 FROM public.whatsapp_messages m WHERE m.conversation_id = v.id);
  UPDATE public.whatsapp_conversations v SET unread_count = n.unread
    FROM (SELECT x.id, count(m.id) FILTER (WHERE m.direction = 'in' AND m.read_at IS NULL)::int AS unread
            FROM public.whatsapp_conversations x
            LEFT JOIN public.whatsapp_messages m ON m.conversation_id = x.id
           WHERE x.unread_count > 0 GROUP BY x.id) n
   WHERE n.id = v.id AND v.unread_count <> n.unread;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('whatsapp-purge', '23 3 * * *', 'SELECT public.whatsapp_purge()');
  ELSE
    RAISE NOTICE 'pg_cron missing: WhatsApp retention will not run';
  END IF;
END $$;

-- Storage paths of a company's WhatsApp media, for deleting them. Files have
-- to go through the Storage API; deleting rows would leave the bytes on disk.
CREATE OR REPLACE FUNCTION public.whatsapp_media_paths(p_company_id uuid, p_limit int DEFAULT 500)
RETURNS SETOF text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT o.name FROM storage.objects o
   WHERE o.bucket_id = 'whatsapp-media' AND o.name LIKE p_company_id::text || '/%'
   ORDER BY o.name LIMIT p_limit
$$;

-- ─── 6. Members ─────────────────────────────────────────────────────────────

-- Marks incoming messages as seen, up to the newest one the caller had on
-- screen, so a message arriving meanwhile stays unread. Returns that
-- message's wamid for the read receipt, NULL when nothing was unread.
CREATE OR REPLACE FUNCTION public.whatsapp_mark_read(p_conversation_id uuid, p_up_to_message_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_until timestamptz;
  v_wamid text;
  v_count int;
BEGIN
  PERFORM 1 FROM public.whatsapp_conversations
   WHERE id = p_conversation_id AND company_id = public.my_company_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'conversation_not_found' USING ERRCODE = 'P0002'; END IF;

  SELECT created_at INTO v_until FROM public.whatsapp_messages
   WHERE id = p_up_to_message_id AND conversation_id = p_conversation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message_not_found' USING ERRCODE = 'P0002'; END IF;

  WITH seen AS (
    UPDATE public.whatsapp_messages SET read_at = now()
     WHERE conversation_id = p_conversation_id AND direction = 'in'
       AND read_at IS NULL AND created_at <= v_until
    RETURNING wamid, created_at
  )
  SELECT (array_agg(wamid ORDER BY created_at DESC))[1], count(*) INTO v_wamid, v_count FROM seen;

  IF v_count > 0 THEN
    UPDATE public.whatsapp_conversations SET unread_count = greatest(unread_count - v_count, 0)
     WHERE id = p_conversation_id;
  END IF;
  RETURN v_wamid;
END $$;

-- Patch of status / machine_id / custom_name; keys left out stay as they are.
CREATE OR REPLACE FUNCTION public.whatsapp_update_conversation(p_conversation_id uuid, p_patch jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_company uuid := public.my_company_id();
  v_machine uuid := nullif(p_patch->>'machine_id', '')::uuid;
BEGIN
  IF v_machine IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public."vendingMachine" WHERE id = v_machine AND company = v_company
  ) THEN
    RAISE EXCEPTION 'machine_not_found' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.whatsapp_conversations SET
    status      = CASE WHEN p_patch ? 'status'      THEN p_patch->>'status' ELSE status END,
    machine_id  = CASE WHEN p_patch ? 'machine_id'  THEN v_machine ELSE machine_id END,
    custom_name = CASE WHEN p_patch ? 'custom_name' THEN nullif(btrim(p_patch->>'custom_name'), '') ELSE custom_name END
  WHERE id = p_conversation_id AND company_id = v_company;
  IF NOT FOUND THEN RAISE EXCEPTION 'conversation_not_found' USING ERRCODE = 'P0002'; END IF;
END $$;

-- "I have this chat open" / "I am typing" / "I left". Returns what everybody
-- else in the company is doing, so a client that missed realtime events is
-- right again with its next heartbeat. NULL state = only ask.
CREATE OR REPLACE FUNCTION public.whatsapp_presence_update(p_conversation_id uuid DEFAULT NULL, p_state text DEFAULT NULL)
RETURNS TABLE (conversation_id uuid, user_id uuid, name text, state text, age_ms int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
#variable_conflict use_column
DECLARE
  v_company uuid := public.my_company_id();
  v_user    uuid := auth.uid();
BEGIN
  IF p_state IS NOT NULL THEN
    INSERT INTO public.whatsapp_presence AS p (conversation_id, user_id, company_id, name, state, updated_at)
    SELECT c.id, v_user, v_company,
           coalesce((SELECT coalesce(nullif(btrim(concat_ws(' ', u.first_name, u.last_name)), ''), u.email)
                       FROM public.users u WHERE u.id = v_user), '?'),
           p_state, clock_timestamp()
      FROM public.whatsapp_conversations c
     WHERE c.id = p_conversation_id AND c.company_id = v_company
    ON CONFLICT ON CONSTRAINT whatsapp_presence_pkey DO UPDATE
      SET state = excluded.state, name = excluded.name, updated_at = excluded.updated_at;
  END IF;
  RETURN QUERY
    SELECT p.conversation_id, p.user_id, p.name, p.state,
           (extract(epoch FROM clock_timestamp() - p.updated_at) * 1000)::int
      FROM public.whatsapp_presence p
     WHERE p.company_id = v_company AND p.user_id <> v_user AND p.state <> 'left'
       AND p.updated_at > now() - interval '1 minute';
END $$;

-- "Load again" on media that could not be fetched.
CREATE OR REPLACE FUNCTION public.whatsapp_retry_media(p_message_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_company uuid;
BEGIN
  UPDATE public.whatsapp_messages SET media_status = 'pending'
   WHERE id = p_message_id AND company_id = public.my_company_id()
     AND direction = 'in' AND media_status = 'failed' AND media_id IS NOT NULL
  RETURNING company_id INTO v_company;
  IF v_company IS NULL THEN RETURN false; END IF;
  INSERT INTO public.whatsapp_jobs (company_id, message_id, kind) VALUES (v_company, p_message_id, 'download')
  ON CONFLICT (message_id, kind) DO UPDATE
    SET attempts = 0, next_attempt_at = now(), locked_until = NULL, last_error = NULL;
  RETURN true;
END $$;

-- Replies this calendar month (UTC): Meta charges beyond a free allowance.
CREATE OR REPLACE FUNCTION public.whatsapp_month_usage()
RETURNS TABLE (channel_id uuid, sent bigint) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT m.channel_id, count(*) FROM public.whatsapp_messages m
   WHERE m.company_id = public.my_company_id() AND m.direction = 'out'
     AND m.status IN ('sent', 'delivered', 'read', 'played', 'unknown')
     AND m.wa_timestamp >= date_trunc('month', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'
   GROUP BY m.channel_id
$$;

-- ─── 7. Function privileges ─────────────────────────────────────────────────

DO $$
DECLARE f regprocedure;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure FROM pg_proc p
     WHERE p.pronamespace = 'public'::regnamespace AND p.proname LIKE 'whatsapp\_%'
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
  END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION public.whatsapp_retry_media(uuid)               TO authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_presence_update(uuid, text)     TO authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_month_usage()                   TO authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_mark_read(uuid, uuid)            TO authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_update_conversation(uuid, jsonb) TO authenticated;
