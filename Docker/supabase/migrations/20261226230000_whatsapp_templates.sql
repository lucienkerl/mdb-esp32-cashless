-- WhatsApp: message templates, to write to a customer again after the
-- 24-hour window. Meta charges each delivered template (price per category
-- and country), so the clients say so before anyone sends one.
--
-- The edge function picks the template from Meta's approved list and renders
-- the text the customer sees into `body`; `payload.template` keeps what was
-- sent (name, language, category, params) for the record and for a retry.

ALTER TABLE public.whatsapp_messages DROP CONSTRAINT IF EXISTS whatsapp_messages_type_check;
ALTER TABLE public.whatsapp_messages ADD CONSTRAINT whatsapp_messages_type_check CHECK (type IN (
  'text', 'image', 'video', 'audio', 'voice', 'document', 'sticker',
  'location', 'contacts', 'unsupported', 'template'));

-- Like whatsapp_begin_send for text, without the window check.
CREATE OR REPLACE FUNCTION public.whatsapp_begin_template_send(
  p_company_id uuid, p_conversation_id uuid, p_user_id uuid, p_client_id uuid,
  p_body text, p_template jsonb, p_seen_message_id uuid DEFAULT NULL
)
RETURNS TABLE (message_id uuid, created boolean)
LANGUAGE plpgsql SET search_path = '' AS $$
#variable_conflict use_column
DECLARE
  c    public.whatsapp_conversations;
  v_id uuid;
BEGIN
  SELECT * INTO c FROM public.whatsapp_conversations
   WHERE id = p_conversation_id AND company_id = p_company_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'conversation_not_found' USING ERRCODE = 'P0002'; END IF;

  SELECT m.id INTO v_id FROM public.whatsapp_messages m
   WHERE m.company_id = p_company_id AND m.client_id = p_client_id;
  IF FOUND THEN
    RETURN QUERY SELECT v_id, false;
    RETURN;
  END IF;

  IF p_seen_message_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.whatsapp_messages seen
      JOIN public.whatsapp_messages m ON m.conversation_id = seen.conversation_id AND m.created_at > seen.created_at
     WHERE seen.id = p_seen_message_id AND seen.conversation_id = c.id
       AND m.direction = 'out' AND m.status <> 'failed' AND m.sent_by IS DISTINCT FROM p_user_id
  ) THEN
    RAISE EXCEPTION 'newer_reply' USING ERRCODE = 'P0001';
  END IF;

  IF coalesce(btrim(p_body), '') = '' OR jsonb_typeof(p_template) <> 'object' OR p_template->>'name' IS NULL THEN
    RAISE EXCEPTION 'invalid_template' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.whatsapp_messages
    (company_id, channel_id, conversation_id, client_id, direction, type, body, status, sent_by, payload)
  VALUES
    (p_company_id, c.channel_id, c.id, p_client_id, 'out', 'template', p_body, 'sending', p_user_id,
     jsonb_build_object('template', p_template))
  RETURNING id INTO v_id;

  UPDATE public.whatsapp_conversations SET
    last_message_at = now(), last_message_preview = left(p_body, 200),
    last_message_type = 'template', last_message_direction = 'out'
  WHERE id = c.id;

  RETURN QUERY SELECT v_id, true;
END $$;

REVOKE ALL ON FUNCTION public.whatsapp_begin_template_send(uuid, uuid, uuid, uuid, text, jsonb, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_begin_template_send(uuid, uuid, uuid, uuid, text, jsonb, uuid)
  TO service_role;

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
    -- A template is allowed outside the 24-hour window; that is its point.
    IF m.type <> 'template' THEN
      PERFORM public.whatsapp_assert_window(
        (SELECT last_inbound_at FROM public.whatsapp_conversations WHERE id = m.conversation_id));
    END IF;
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
    IF m.type NOT IN ('text', 'template') THEN
      INSERT INTO public.whatsapp_jobs (company_id, message_id, kind) VALUES (p_company_id, m.id, 'send')
      ON CONFLICT (message_id, kind) DO UPDATE
        SET attempts = 0, next_attempt_at = now(), locked_until = NULL, handed_over_at = NULL, last_error = NULL;
    END IF;
    RETURN QUERY SELECT true, m.conversation_id, m.type, m.body, m.reply_to_wamid;
  ELSE
    RETURN QUERY SELECT false, m.conversation_id, m.type, m.body, m.reply_to_wamid;
  END IF;
END $$;
