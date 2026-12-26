/**
 * whatsapp-send — what a member does in a WhatsApp conversation.
 *
 * POST { action: 'text', conversation_id, client_id, text, reply_to_message_id?, seen_message_id? } → { message }
 * POST { action: 'media', conversation_id, client_id, type, path, mime_type?, file_name?, text?, reply_to_message_id?, seen_message_id? }
 *      type: image | video | voice | document. The app first uploads the file to
 *      whatsapp-media/{company_id}/outgoing/{client_id}/<name>; text = caption.
 *      The media worker converts and sends it, `status` follows over realtime.
 * POST { action: 'retry', message_id, seen_message_id? }  sends a failed or unknown message again → { message }
 * POST { action: 'reaction', message_id, emoji }            '' removes it         → { ok }
 * POST { action: 'read', conversation_id, up_to_message_id }                      → { ok }
 * POST { action: 'templates', conversation_id }  approved templates of the chat's number → { templates }
 * POST { action: 'template', conversation_id, client_id, name, language, params: string[], seen_message_id? }
 *      sends a template — the only way to write after the 24-hour window. Meta
 *      charges every delivered template; the apps say so before sending → { message }
 *
 * `seen_message_id`: newest message when the person began to write. If a colleague
 * replied since, nothing is sent: 409 { error: 'newer_reply', message } with that
 * reply; send again with its id (or without) once the person wants both.
 *
 * `client_id` is a UUID the app makes up per message. Repeating a request with
 * the same one returns the existing message and never sends twice.
 *
 * A send always answers 200 with the message once it is booked; `status` tells
 * how it went: sent | failed | unknown (Meta did not answer — it may have
 * arrived, so nobody retries automatically).
 *
 * Auth: any member of the company, admin or viewer.
 */
import { resolveCaller, whatsappEnabled } from '../_shared/whatsapp/caller.ts'
import { markRead, reactionMessage, sendMessage, sentMessageId, textMessage } from '../_shared/whatsapp/client.ts'
import { fetchTemplates, renderTemplate, type Template, templateMessage, templateValues } from '../_shared/whatsapp/templates.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, apikey, x-client-info',
}
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const MAX_TEXT = 4096
const MAX_CAPTION = 1024
const WINDOW_MS = 24 * 60 * 60 * 1000
const MESSAGE_COLUMNS =
  'id, conversation_id, wamid, client_id, direction, type, body, reply_to_wamid, reaction_in, reaction_out, ' +
  'media_path, playback_path, thumb_path, mime_type, file_name, file_size, duration_ms, media_status, payload, read_at, ' +
  'status, error_code, error_text, sent_by, wa_timestamp, created_at'

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
const clean = (v: unknown) => (typeof v === 'string' ? v.replaceAll('\u0000', '').trim() : '')
const isUuid = (v: unknown): v is string => typeof v === 'string' && UUID_RE.test(v)

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: cors })
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405)

  try {
    const caller = await resolveCaller(req)
    if (!caller) return json({ error: 'unauthorized' }, 401)
    if (caller === 'no_company') return json({ error: 'forbidden' }, 403)
    if (!whatsappEnabled()) return json({ error: 'channel_disabled' }, 409)
    const { db, asUser, userId, companyId } = caller

    const body = await req.json().catch(() => null) as Record<string, unknown> | null
    if (!body) return json({ error: 'invalid_json' }, 400)

    // Everything is looked up through the caller's company, never by id alone.
    const loadConversation = async (id: string) => {
      const { data, error } = await db
        .from('whatsapp_conversations')
        .select('id, wa_id, wa_user_id, last_inbound_at, whatsapp_channels(phone_number_id, waba_id, enabled, send_read_receipts, whatsapp_secrets(access_token))')
        .eq('id', id).eq('company_id', companyId).maybeSingle()
      if (error) throw error
      if (!data) return null
      const channel = data.whatsapp_channels as unknown as {
        phone_number_id: string
        waba_id: string
        enabled: boolean
        send_read_receipts: boolean
        whatsapp_secrets: { access_token: string } | null
      }
      return {
        to: { waId: data.wa_id as string | null, userId: data.wa_user_id as string | null },
        sendReadReceipts: channel.send_read_receipts,
        lastInboundAt: data.last_inbound_at as string | null,
        wabaId: channel.waba_id,
        creds: channel.enabled && channel.whatsapp_secrets
          ? { phoneNumberId: channel.phone_number_id, accessToken: channel.whatsapp_secrets.access_token }
          : null,
      }
    }

    const knownErrors: Record<string, number> = {
      window_closed: 409, conversation_not_found: 404, reply_target_not_found: 404,
      message_not_found: 404, file_not_found: 404, invalid_type: 400, invalid_template: 400,
    }
    const loadMessage = async (id: string) => {
      const { data, error } = await db
        .from('whatsapp_messages').select(MESSAGE_COLUMNS).eq('id', id).eq('company_id', companyId).single()
      if (error) throw error
      return json({ message: data })
    }
    const newerReply = async (conversationId: string) => {
      const { data: reply, error } = await db.from('whatsapp_messages').select(MESSAGE_COLUMNS)
        .eq('conversation_id', conversationId).eq('company_id', companyId)
        .eq('direction', 'out').neq('status', 'failed').or(`sent_by.is.null,sent_by.neq.${userId}`)
        .order('created_at', { ascending: false }).limit(1).maybeSingle()
      if (error) throw error
      return json({ error: 'newer_reply', message: reply }, 409)
    }
    type Conversation = NonNullable<Awaited<ReturnType<typeof loadConversation>>>
    const deliverText = async (conversation: Conversation, messageId: string, text: string, quoted: string | null) => {
      const result = await sendMessage(conversation.creds!, textMessage(conversation.to, text, quoted))
      const wamid = result.outcome === 'ok' ? sentMessageId(result.data) : null
      const { error } = await db.rpc('whatsapp_finish_send', {
        p_message_id: messageId,
        p_status: result.outcome === 'rejected' ? 'failed' : wamid ? 'sent' : 'unknown',
        p_wamid: wamid,
        p_error_code: result.outcome === 'rejected' ? result.code : null,
        p_error_text: result.outcome === 'ok' ? null : result.message,
      })
      if (error) throw error
    }
    const deliverTemplate = async (conversation: Conversation, messageId: string, template: Template, values: string[]) => {
      const result = await sendMessage(conversation.creds!, templateMessage(conversation.to, template, values))
      const wamid = result.outcome === 'ok' ? sentMessageId(result.data) : null
      const { error } = await db.rpc('whatsapp_finish_send', {
        p_message_id: messageId,
        p_status: result.outcome === 'rejected' ? 'failed' : wamid ? 'sent' : 'unknown',
        p_wamid: wamid,
        p_error_code: result.outcome === 'rejected' ? result.code : null,
        p_error_text: result.outcome === 'ok' ? null : result.message,
      })
      if (error) throw error
    }
    /** Meta's approved list, so nobody sends a template that is not (or no longer) approved. */
    const approvedTemplates = async (conversation: Conversation) => {
      const result = await fetchTemplates(conversation.creds!.accessToken, conversation.wabaId)
      if (result.outcome !== 'ok') return null
      return result.templates ?? []
    }

    if (body.action === 'templates') {
      if (!isUuid(body.conversation_id)) return json({ error: 'invalid_id' }, 400)
      const conversation = await loadConversation(body.conversation_id)
      if (!conversation) return json({ error: 'conversation_not_found' }, 404)
      if (!conversation.creds) return json({ error: 'channel_disabled' }, 409)
      const templates = await approvedTemplates(conversation)
      if (!templates) return json({ error: 'templates_unavailable' }, 502)
      return json({ templates })
    }

    if (body.action === 'template') {
      const seen = body.seen_message_id ?? null
      if (!isUuid(body.conversation_id) || !isUuid(body.client_id) || (seen !== null && !isUuid(seen))) {
        return json({ error: 'invalid_id' }, 400)
      }
      const conversation = await loadConversation(body.conversation_id)
      if (!conversation) return json({ error: 'conversation_not_found' }, 404)
      if (!conversation.creds) return json({ error: 'channel_disabled' }, 409)
      const templates = await approvedTemplates(conversation)
      if (!templates) return json({ error: 'templates_unavailable' }, 502)
      const template = templates.find(t => t.supported && t.name === body.name && t.language === body.language)
      if (!template) return json({ error: 'template_not_found' }, 404)
      const values = templateValues(template, body.params ?? [])
      if (!values) return json({ error: 'invalid_params' }, 400)

      const { data: booked, error: bookError } = await db.rpc('whatsapp_begin_template_send', {
        p_company_id: companyId, p_conversation_id: body.conversation_id, p_user_id: userId,
        p_client_id: body.client_id.toLowerCase(), p_body: renderTemplate(template, values),
        p_template: { name: template.name, language: template.language, category: template.category, params: values },
        p_seen_message_id: seen,
      })
      if (bookError?.message === 'newer_reply') return await newerReply(body.conversation_id)
      if (bookError) {
        if (knownErrors[bookError.message]) return json({ error: bookError.message }, knownErrors[bookError.message])
        throw bookError
      }
      const { message_id: messageId, created } = booked[0]
      if (created) await deliverTemplate(conversation, messageId, template, values)
      return await loadMessage(messageId)
    }

    if (body.action === 'text' || body.action === 'media') {
      const isMedia = body.action === 'media'
      const text = clean(body.text)
      const replyTo = body.reply_to_message_id ?? null
      const seen = body.seen_message_id ?? null
      if (!isUuid(body.conversation_id) || !isUuid(body.client_id) || (replyTo !== null && !isUuid(replyTo)) ||
        (seen !== null && !isUuid(seen))) {
        return json({ error: 'invalid_id' }, 400)
      }
      if (!isMedia && !text) return json({ error: 'text_required' }, 400)
      const max = isMedia ? MAX_CAPTION : MAX_TEXT
      if (text.length > max) return json({ error: 'text_too_long', max }, 400)

      const conversation = await loadConversation(body.conversation_id)
      if (!conversation) return json({ error: 'conversation_not_found' }, 404)
      if (!conversation.creds) return json({ error: 'channel_disabled' }, 409)

      const { data: booked, error: bookError } = await db.rpc('whatsapp_begin_send', {
        p_company_id: companyId, p_conversation_id: body.conversation_id, p_user_id: userId,
        p_client_id: body.client_id.toLowerCase(), p_body: text || null, p_reply_to_message_id: replyTo,
        p_seen_message_id: seen,
        ...(isMedia
          ? {
            p_type: typeof body.type === 'string' && body.type !== 'text' ? body.type : 'invalid',
            p_media_path: typeof body.path === 'string' ? body.path : null,
            p_mime_type: clean(body.mime_type).slice(0, 200) || null,
            p_file_name: clean(body.file_name).slice(0, 255) || null,
          }
          : {}),
      })
      if (bookError?.message === 'newer_reply') return await newerReply(body.conversation_id)
      if (bookError) {
        if (knownErrors[bookError.message]) return json({ error: bookError.message }, knownErrors[bookError.message])
        throw bookError
      }
      const { message_id: messageId, created, reply_to_wamid: quoted } = booked[0]
      if (created && !isMedia) await deliverText(conversation, messageId, text, quoted)
      return await loadMessage(messageId)
    }

    if (body.action === 'retry') {
      const seen = body.seen_message_id ?? null
      if (!isUuid(body.message_id) || (seen !== null && !isUuid(seen))) return json({ error: 'invalid_id' }, 400)
      const { data: target, error: targetError } = await db
        .from('whatsapp_messages').select('conversation_id')
        .eq('id', body.message_id).eq('company_id', companyId).maybeSingle()
      if (targetError) throw targetError
      const conversation = target && await loadConversation(target.conversation_id)
      if (!conversation) return json({ error: 'message_not_found' }, 404)
      if (!conversation.creds) return json({ error: 'channel_disabled' }, 409)
      const { data: rows, error } = await db.rpc('whatsapp_retry_send', {
        p_company_id: companyId, p_message_id: body.message_id, p_user_id: userId, p_seen_message_id: seen,
      })
      if (error?.message === 'newer_reply') return await newerReply(target.conversation_id)
      if (error) {
        if (knownErrors[error.message]) return json({ error: error.message }, knownErrors[error.message])
        throw error
      }
      const row = rows[0]
      if (row.started && row.type === 'text') await deliverText(conversation, body.message_id, row.body, row.reply_to_wamid)
      if (row.started && row.type === 'template') {
        // Sent again exactly as booked, if Meta still has it approved.
        const { data: m, error: mError } = await db.from('whatsapp_messages').select('payload').eq('id', body.message_id).single()
        if (mError) throw mError
        const sent = (m.payload as { template?: { name?: string; language?: string; params?: string[] } } | null)?.template
        const templates = await approvedTemplates(conversation)
        const template = templates?.find(t => t.supported && t.name === sent?.name && t.language === sent?.language)
        const values = template && templateValues(template, sent?.params ?? [])
        if (template && values) await deliverTemplate(conversation, body.message_id, template, values)
        else {
          const { error: fError } = await db.rpc('whatsapp_finish_send', {
            p_message_id: body.message_id, p_status: 'failed', p_error_text: 'template_not_found',
          })
          if (fError) throw fError
        }
      }
      return await loadMessage(body.message_id)
    }

    if (body.action === 'reaction') {
      if (!isUuid(body.message_id)) return json({ error: 'invalid_id' }, 400)
      if (typeof body.emoji !== 'string' || body.emoji.length > 32) return json({ error: 'invalid_emoji' }, 400)

      const { data: target, error: targetError } = await db
        .from('whatsapp_messages').select('id, wamid, conversation_id')
        .eq('id', body.message_id).eq('company_id', companyId).maybeSingle()
      if (targetError) throw targetError
      if (!target?.wamid) return json({ error: 'message_not_found' }, 404)
      const conversation = await loadConversation(target.conversation_id)
      if (!conversation?.creds) return json({ error: 'channel_disabled' }, 409)
      if (!conversation.lastInboundAt || Date.now() - Date.parse(conversation.lastInboundAt) >= WINDOW_MS) {
        return json({ error: 'window_closed' }, 409)
      }

      const result = await sendMessage(conversation.creds, reactionMessage(conversation.to, target.wamid, body.emoji))
      if (result.outcome !== 'ok') return json({ error: 'send_failed', message: result.message }, 502)
      const { error } = await db
        .from('whatsapp_messages').update({ reaction_out: body.emoji || null }).eq('id', target.id)
      if (error) throw error
      return json({ ok: true })
    }

    if (body.action === 'read') {
      if (!isUuid(body.conversation_id) || !isUuid(body.up_to_message_id)) return json({ error: 'invalid_id' }, 400)
      // As the user, so the RPC's own company check applies.
      const { data: wamid, error } = await asUser.rpc('whatsapp_mark_read', {
        p_conversation_id: body.conversation_id, p_up_to_message_id: body.up_to_message_id,
      })
      if (error?.code === 'P0002') return json({ error: error.message }, 404)
      if (error) throw error
      if (wamid) {
        // Blue ticks are a courtesy; read is read even if Meta is unreachable.
        const conversation = await loadConversation(body.conversation_id)
        if (conversation?.creds && conversation.sendReadReceipts) {
          const result = await markRead(conversation.creds, wamid)
          if (result.outcome !== 'ok') console.warn('[whatsapp-send] read receipt failed:', result.message)
        }
      }
      return json({ ok: true })
    }

    return json({ error: 'unknown_action' }, 400)
  } catch (err) {
    console.error('[whatsapp-send]', (err as Error)?.message ?? err)
    return json({ error: 'internal_error' }, 500)
  }
})
