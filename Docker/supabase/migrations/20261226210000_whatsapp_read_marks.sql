-- WhatsApp: who in the team has read how far, and when each delivery status
-- arrived. Feeds the "Info" view of a message (exact times, sent by, read by).
--
--   whatsapp_read_marks   one row each time a member's read position in a chat
--                         moves forward ("everything that arrived up to
--                         up_to was on my screen at read_at"). When a member
--                         read a message = the first mark at or past it.
--   whatsapp_messages.status_times   {"sent": ts, "delivered": ts, ...} for
--                         outgoing messages, the first time each status came.
--
-- Written only by SECURITY DEFINER functions; read only through
-- whatsapp_message_info(). Idempotent.

CREATE TABLE IF NOT EXISTS public.whatsapp_read_marks (
  id              bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  conversation_id uuid        NOT NULL REFERENCES public.whatsapp_conversations(id) ON DELETE CASCADE,
  company_id      uuid        NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  user_id         uuid        NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  up_to           timestamptz NOT NULL,
  read_at         timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS whatsapp_read_marks_chat_idx
  ON public.whatsapp_read_marks (conversation_id, user_id, up_to);

ALTER TABLE public.whatsapp_read_marks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.whatsapp_read_marks FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.whatsapp_read_marks TO service_role;

ALTER TABLE public.whatsapp_messages ADD COLUMN IF NOT EXISTS status_times jsonb;

-- ─── Read position ─────────────────────────────────────────────────────────

-- Internal: moves the caller's position forward to the message's arrival.
-- No row when it does not move, so the table only grows with real reading.
CREATE OR REPLACE FUNCTION public.whatsapp_record_read(p_conversation_id uuid, p_company_id uuid, p_up_to timestamptz)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL OR p_up_to IS NULL THEN RETURN; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_conversation_id::text || v_user::text, 0));
  IF EXISTS (SELECT 1 FROM public.whatsapp_read_marks
              WHERE conversation_id = p_conversation_id AND user_id = v_user AND up_to >= p_up_to) THEN
    RETURN;
  END IF;
  INSERT INTO public.whatsapp_read_marks (conversation_id, company_id, user_id, up_to)
  VALUES (p_conversation_id, p_company_id, v_user, p_up_to);
END $$;
REVOKE ALL ON FUNCTION public.whatsapp_record_read(uuid, uuid, timestamptz) FROM PUBLIC, anon, authenticated;

-- Called by the apps while a chat is on screen, with the newest message shown
-- (incoming or outgoing). Unlike whatsapp_mark_read it sends nothing to the
-- customer and changes no unread count.
CREATE OR REPLACE FUNCTION public.whatsapp_member_seen(p_conversation_id uuid, p_up_to_message_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_company uuid;
  v_until   timestamptz;
BEGIN
  SELECT c.company_id, m.created_at INTO v_company, v_until
    FROM public.whatsapp_conversations c
    JOIN public.whatsapp_messages m ON m.conversation_id = c.id
   WHERE c.id = p_conversation_id AND c.company_id = public.my_company_id() AND m.id = p_up_to_message_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message_not_found' USING ERRCODE = 'P0002'; END IF;
  PERFORM public.whatsapp_record_read(p_conversation_id, v_company, v_until);
END $$;

-- Same as before, plus the caller's read position (apps that do not know
-- whatsapp_member_seen yet still leave a trace).
CREATE OR REPLACE FUNCTION public.whatsapp_mark_read(p_conversation_id uuid, p_up_to_message_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_company uuid;
  v_until   timestamptz;
  v_wamid   text;
  v_count   int;
BEGIN
  SELECT company_id INTO v_company FROM public.whatsapp_conversations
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
  PERFORM public.whatsapp_record_read(p_conversation_id, v_company, v_until);
  RETURN v_wamid;
END $$;

-- ─── Status times ──────────────────────────────────────────────────────────

-- Keeps the first time a status came, also for one that is not applied
-- because a higher one overtook it ("read" before "delivered").
CREATE OR REPLACE FUNCTION public.whatsapp_stamp_status(p_status_times jsonb, p_status text)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN coalesce(p_status_times, '{}'::jsonb) ? p_status THEN p_status_times
              ELSE coalesce(p_status_times, '{}'::jsonb) || jsonb_build_object(p_status, now()) END
$$;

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
  IF NOT coalesce(v_apply, false) THEN
    UPDATE public.whatsapp_messages SET status_times = public.whatsapp_stamp_status(status_times, p_status)
     WHERE id = v_id AND NOT coalesce(status_times ? p_status, false);
    RETURN false;
  END IF;

  UPDATE public.whatsapp_messages SET
    status       = p_status,
    error_code   = CASE WHEN p_status = 'failed' THEN p_error_code END,
    error_text   = CASE WHEN p_status = 'failed' THEN p_error_text END,
    status_times = public.whatsapp_stamp_status(status_times, p_status)
  WHERE id = v_id;
  RETURN true;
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
    error_code = p_error_code, error_text = p_error_text,
    status_times = public.whatsapp_stamp_status(status_times, p_status)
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

-- ─── Info view ─────────────────────────────────────────────────────────────

-- Everything the "Info" sheet of one message shows. Every member of the
-- company is listed once: with read_at when they had it on screen (the
-- sender counts as having seen their own message when it was written),
-- without when not yet.
CREATE OR REPLACE FUNCTION public.whatsapp_message_info(p_message_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  m public.whatsapp_messages;
  v_members jsonb;
BEGIN
  SELECT * INTO m FROM public.whatsapp_messages
   WHERE id = p_message_id AND company_id = public.my_company_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'message_not_found' USING ERRCODE = 'P0002'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', x.name, 'read_at', x.read_at)
                            ORDER BY x.read_at NULLS LAST, x.name), '[]'::jsonb)
    INTO v_members
    FROM (
      SELECT om.user_id,
             coalesce(nullif(btrim(concat_ws(' ', u.first_name, u.last_name)), ''), u.email, '?') AS name,
             CASE WHEN om.user_id = m.sent_by THEN m.created_at
                  ELSE (SELECT min(r.read_at) FROM public.whatsapp_read_marks r
                         WHERE r.conversation_id = m.conversation_id AND r.user_id = om.user_id
                           AND r.up_to >= m.created_at) END AS read_at
        FROM public.organization_members om
        LEFT JOIN public.users u ON u.id = om.user_id
       WHERE om.company_id = m.company_id
    ) x;

  RETURN jsonb_build_object(
    'id', m.id,
    'direction', m.direction,
    'type', m.type,
    'wa_timestamp', m.wa_timestamp,
    'created_at', m.created_at,
    'status', m.status,
    'status_times', coalesce(m.status_times, '{}'::jsonb),
    'error_text', m.error_text,
    'sent_by', m.sent_by,
    'team_read_at', m.read_at,
    'members', v_members
  );
END $$;

GRANT EXECUTE ON FUNCTION public.whatsapp_member_seen(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_message_info(uuid)      TO authenticated;
