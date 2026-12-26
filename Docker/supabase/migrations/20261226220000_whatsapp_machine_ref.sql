-- Machine reference in the prefilled WhatsApp text of posters and stickers.
--
-- The QR code opens WhatsApp with e.g. "Hallo, ich habe ein Problem am
-- Bahnhof. #1a2b3c4d": the first eight hex digits of the machine id. A chat
-- whose message carries such a code is assigned to that machine straight away,
-- without depending on the machine name (which customers edit, and which
-- several machines can share). Old posters without a code keep the name match.

CREATE OR REPLACE FUNCTION public.whatsapp_machine_ref(p_company_id uuid, p_text text)
RETURNS uuid LANGUAGE sql STABLE SET search_path = '' AS $$
  WITH refs AS (
    SELECT DISTINCT lower(r[1]) AS code
      FROM regexp_matches(coalesce(p_text, ''), '#([0-9A-Fa-f]{8})(?![0-9A-Za-z])', 'g') AS r
  ), hits AS (
    SELECT m.id FROM public."vendingMachine" m JOIN refs ON left(m.id::text, 8) = refs.code
     WHERE m.company = p_company_id
  )
  -- Exactly one machine, or none: two codes in one message, or two machines
  -- sharing a prefix, leave the chat to a human.
  SELECT id FROM hits WHERE (SELECT count(*) FROM hits) = 1
$$;

REVOKE ALL ON FUNCTION public.whatsapp_machine_ref(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_machine_ref(uuid, text) TO service_role;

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
    -- The poster's WhatsApp code names the machine outright, so it wins even
    -- over a chat assigned earlier: the customer is now at that machine.
    machine_id   = coalesce(public.whatsapp_machine_ref(v_company, p_body), c.machine_id,
                            CASE WHEN v_assign THEN public.whatsapp_match_machine(v_company, p_body) END),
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
