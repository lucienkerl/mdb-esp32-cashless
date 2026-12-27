# WhatsApp in the inbox

Customers write to a company's WhatsApp number, the team reads and answers together in VMflow. Official WhatsApp Cloud API, opt-in per company, no phone that has to stay online.

## Several companies on one server

| | |
|---|---|
| Credentials | Every company connects its **own** Meta app and number (Settings, admins only). They are stored in `whatsapp_secrets`, readable by the service role only, and never returned by any function. |
| Webhook | Every number has its own URL (`?channel=<uuid>`), checked against that company's app secret. |
| Chats, files | RLS on `my_company_id()`; files live under `{company_id}/…` in a private bucket. |
| Server load | The media worker gives each company at most `WHATSAPP_JOBS_PER_COMPANY` slots at a time, in turns. |
| Disk space | `WHATSAPP_MAX_STORAGE_MB_PER_COMPANY` (0 = no limit). Beyond it messages still arrive, their media does not. |
| Off switch | `WHATSAPP_ENABLED=false` stops the feature for every company on the server: nothing is received or sent (`channel_disabled`), the settings card is gone, no number can be connected. Chats that already exist stay readable. |

Per company, in Settings: on/off, how long chats are kept, read receipts, message text in notifications, automatic machine assignment. Per person: the notification matrix.

**Machine assignment.** The WhatsApp QR on posters prefills the message with the machine code `#<first 8 hex digits of the machine id>` (`whatsappMachineRef` in `app/lib/printSheet.ts`). `whatsapp_machine_ref` reads it at ingest: a code that names exactly one machine of the company assigns the chat to it, also when automatic assignment is off and also over an earlier assignment (the customer is now at that machine). Without a code, the name match applies when automatic assignment is on, and only to a chat that has no machine yet. Old posters have no code; reprint them to get it.

Not covered: credentials are stored unencrypted in the database, like the Stripe and Anthropic keys. Protect database backups accordingly.

## Setting it up (admin)

1. Create an app with the WhatsApp product at developers.facebook.com and add your number (or use the test number).
2. Create a system user with `whatsapp_business_messaging` and `whatsapp_business_management` and generate a token.
3. VMflow → Settings → WhatsApp: enter phone number ID, WhatsApp Business account ID, token and app secret. They are checked against Meta before anything is stored.
4. Copy the webhook URL and verify token shown there into the Meta app (WhatsApp → Configuration) and subscribe to the field `messages`.
5. Back in VMflow press "Receive messages" and send a message from your phone.

## Client contract

Tables (select only, RLS, realtime on all three): `whatsapp_conversations`, `whatsapp_messages`, `whatsapp_presence`; plus `whatsapp_channels` (no realtime). Shapes and rules: `management-frontend/app/lib/whatsapp.ts`.

The WhatsApp area is shown when the company has an enabled row in `whatsapp_channels` **or** any conversation. Otherwise the app looks exactly as before.

RPCs, for every member:

| Call | Effect |
|---|---|
| `whatsapp_update_conversation(p_conversation_id, p_patch)` | jsonb with any of `status` (`open`/`done`), `machine_id` (or null), `custom_name`, `marked_unread` (bool). A chat put back on unread counts like one with unread messages (`unread_count > 0 OR marked_unread`: filters, badges) until somebody in the team opens it: `whatsapp_member_seen` and `whatsapp_mark_read` clear it. A client that marks the chat it shows should leave it, or its next seen call clears the mark again |
| `whatsapp_retry_media(p_message_id)` | fetch failed media again |
| `whatsapp_presence_update(p_conversation_id, p_state)` | `viewing` / `typing` / `left`; answers what all *others* are doing: `[{conversation_id, user_id, name, state, age_ms}]`. Both NULL = only ask |
| `whatsapp_month_usage()` | `[{channel_id, sent}]` this month |
| `whatsapp_member_seen(p_conversation_id, p_up_to_message_id)` | how far this member has read (newest message on screen, either direction); nothing goes to the customer |
| `whatsapp_message_info(p_message_id)` | the "Info" of a message: `wa_timestamp`, `created_at`, `status_times` (first time each delivery status came), `sent_by`, `team_read_at`, `members: [{user_id, name, read_at}]` (every member; `read_at` null = not read yet; the sender counts from `created_at`) |

`POST /functions/v1/whatsapp-send` with the user's token:

| Body | Answer |
|---|---|
| `{action:'text', conversation_id, client_id, text, reply_to_message_id?, seen_message_id?}` | `{message}` |
| `{action:'media', conversation_id, client_id, type, path, mime_type, file_name, text?, reply_to_message_id?, seen_message_id?}` | `{message}`, sent by the worker afterwards |
| `{action:'retry', message_id, seen_message_id?}` | `{message}` |
| `{action:'reaction', message_id, emoji}` (`''` removes) | `{ok}` |
| `{action:'read', conversation_id, up_to_message_id}` | `{ok}`, sends the read receipt |
| `{action:'templates', conversation_id}` | `{templates:[{name, language, category, params, named, header, body, footer, buttons, supported}]}`, Meta's approved list for the chat's messaging account |
| `{action:'template', conversation_id, client_id, name, language, params, seen_message_id?}` | `{message}` (`type: 'template'`, `body` = the text the customer sees, `payload.template` = what was sent) |

Errors: `{error}` with `newer_reply` (409, see below), `window_closed` (409), `channel_disabled` (409), `conversation_not_found`, `message_not_found`, `reply_target_not_found`, `file_not_found` (404), `text_too_long`, `text_required`, `invalid_id`, `invalid_type`, `invalid_emoji` (400), `send_failed` (502, reactions only), `templates_unavailable` (502), `template_not_found` (404), `invalid_params` (400).

**After the 24-hour window: templates, and they cost money.** Free text, media and reactions are refused once the customer's last message is older than 24 hours. The only way to write again is an approved message template (created in Meta's WhatsApp Manager, approved by Meta). Meta charges every delivered template by category and country (Germany, from 1 Oct 2026: utility/authentication about €0.046, marketing about €0.113; service replies inside the window are also charged beyond 1,000 a month per number). It is billed to the payment method of the messaging account; without one Meta stops delivering. Every client must say, before the send, that contacting this customer again is charged (`whatsapp.template.cost.*`). VMflow sends templates with a text header (no variables), body variables (`{{1}}` or named) and static buttons; others are listed with `supported: false`. A failed template can be retried outside the window (`canRetry`). The server never trusts a template sent by the app: it looks the name and language up in Meta's approved list on every send.

Rules every client follows:

- **Merge realtime updates into the row you have.** An UPDATE event leaves out large columns that did not change (the text of a long message when only `status` moves); replacing the row would empty the message.
- **Sending is idempotent through `client_id`** (lowercase UUID, made up once per message and kept until the server answered). After a lost connection repeat the *same* request with the *same* `client_id`. Never invent a new one for a retry.
- The answer is `200` even if Meta refused: look at `message.status`. `failed` → "send again" (`retry`). `unknown` → may have arrived; ask before sending again. Text in `error_text` comes from Meta in English and is a detail, not the main message.
- **Media**: upload first to bucket `whatsapp-media`, path `{company_id}/outgoing/{client_id}/file.<ext>` (`uploadPath`), no upsert. "Already exists" on a repeat means the upload is done. Then call `media`. Voice recordings: any common format (AAC/M4A, WebM/Opus); the worker makes a real WhatsApp voice message of it.
- **Files** are private: use signed URLs (1 h), create new ones when they expired. Play `playback_path ?? media_path`. `media_status`: `pending` → spinner, `failed` → "load again" (incoming only). Documents: download/share, never show inline as HTML.
- **Read**: when a chat is visible in the foreground, send `read` with the newest received message (`lastInboundId`), and again when new ones arrive. Not in the background.
- **How far I have read**: while a chat is visible in the foreground and scrolled to the newest message, call `whatsapp_member_seen` with the message that arrived last in either direction (`lastArrivedId`, by `created_at`), and again when a newer one arrives. `read` records the position too, so older apps still leave a trace.
- **Realtime** misses everything while the app is in the background or offline: reload list and open chat on resume and on reconnect.
- Load messages in pages of 50, newest first by `wa_timestamp`, older ones when scrolling up.
- A quoted message is found by `reply_to_wamid` = `wamid`; it may not be loaded or no longer exist → show "Message" as placeholder.
- Text from customers is plain text. Never render it as HTML/Markdown; only http(s) links become clickable.
- Keep a draft per chat until it is sent.

### Two people in one chat

So that a customer does not get two answers:

1. **Showing who is there.** While a chat is open in the foreground, call `whatsapp_presence_update` with `viewing` when it opens and then every 20 s; with `typing` on input, a non-empty composer and while recording, at once and then at most every 5 s; back to `viewing` after 8 s without input, after sending or when the composer is empty; `left` when leaving the chat or going to the background. On the chat list call it with NULLs every 20 s. In between, realtime events on `whatsapp_presence` (filter `company_id`) keep it live. Age is measured with the local clock from the moment a row arrives (minus `age_ms`), never by comparing `updated_at` with it: `viewing` counts for 45 s, `typing` for 12 s and then as `viewing`. Shown above the composer ("Ben is typing a reply…", "Ben has this chat open too") and in the chat list. A hint only, nothing is blocked. Rules: `activeColleagues`, `presenceLabel` in `whatsapp.ts`.
2. **Holding back a second reply.** Send `seen_message_id` = the newest message from the server that was on screen when the person *began* this message (first character, attachment or start of recording; not the moment of sending). If a colleague replied since, the server sends nothing and answers `409 newer_reply` with that reply in `message`. Show it and ask: "Ben has replied in the meantime: '…'. Send anyway?" Yes → repeat with the *same* `client_id` and `seen_message_id` = `message.id`. No → text goes back to the composer (an attachment stays as an unsent message that can be sent or deleted). This also catches messages that waited for a connection. `retry` follows the same rule: start with `seen_message_id` = the failed message itself (or the newest message the person was already asked about), on `newer_reply` ask, then repeat with the id of that reply.

Push: type `whatsapp`, data `{type, conversation_id, message_id}`; Android notification channel `messages`. A tap opens that chat, also from a cold start. No banner for the chat that is open in the foreground. The push goes only to devices whose app sent `capabilities: ["whatsapp"]` with `register-push` (web always counts as capable); older apps get no WhatsApp push and an icon badge without unread chats (`_shared/push-capabilities.ts`).
