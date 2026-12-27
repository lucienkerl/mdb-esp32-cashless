-- WhatsApp: "mark as unread". A member puts a chat back on unread so it is not
-- forgotten; it counts like a chat with unread messages (list filter, badges)
-- until somebody in the team opens it again. Team-wide, like status.
--
-- Set through whatsapp_update_conversation {"marked_unread": true|false};
-- cleared by whatsapp_member_seen / whatsapp_mark_read, which every client
-- calls when a chat is on screen. Idempotent.

ALTER TABLE public.whatsapp_conversations
  ADD COLUMN IF NOT EXISTS marked_unread boolean NOT NULL DEFAULT false;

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
    status        = CASE WHEN p_patch ? 'status'        THEN p_patch->>'status' ELSE status END,
    machine_id    = CASE WHEN p_patch ? 'machine_id'    THEN v_machine ELSE machine_id END,
    custom_name   = CASE WHEN p_patch ? 'custom_name'   THEN nullif(btrim(p_patch->>'custom_name'), '') ELSE custom_name END,
    marked_unread = CASE WHEN p_patch ? 'marked_unread' THEN coalesce((p_patch->>'marked_unread')::boolean, false) ELSE marked_unread END
  WHERE id = p_conversation_id AND company_id = v_company;
  IF NOT FOUND THEN RAISE EXCEPTION 'conversation_not_found' USING ERRCODE = 'P0002'; END IF;
END $$;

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
  UPDATE public.whatsapp_conversations SET marked_unread = false
   WHERE id = p_conversation_id AND marked_unread;
  PERFORM public.whatsapp_record_read(p_conversation_id, v_company, v_until);
END $$;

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

  UPDATE public.whatsapp_conversations
     SET unread_count = greatest(unread_count - v_count, 0), marked_unread = false
   WHERE id = p_conversation_id AND (v_count > 0 OR marked_unread);
  PERFORM public.whatsapp_record_read(p_conversation_id, v_company, v_until);
  RETURN v_wamid;
END $$;
