/**
 * whatsapp-webhook?channel=<whatsapp_channels.id>
 *
 * GET  Meta's one-time check of the callback URL (hub.challenge).
 * POST Messages and delivery statuses, authenticated by X-Hub-Signature-256.
 *
 * Meta redelivers for up to 7 days until it gets a 200 and offers no way to
 * fetch missed messages later. So: 200 only after everything is stored, 500
 * when the database failed. Redelivery is harmless, the RPCs are idempotent.
 */
import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { getOpenInboxCount } from '../_shared/inbox-notify.ts'
import { notifyUsers } from '../_shared/notify.ts'
import { parseWebhook, type MessageEvent, type WhatsAppEvent } from '../_shared/whatsapp/parse.ts'
import { whatsappEnabled } from '../_shared/whatsapp/caller.ts'
import { pushBody } from '../_shared/whatsapp/push.ts'
import { safeEqual, verifySignature } from '../_shared/whatsapp/signature.ts'

const MAX_BODY_BYTES = 4 * 1024 * 1024 // Meta sends at most 3 MB
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

interface Channel {
  id: string
  company_id: string
  phone_number_id: string
  enabled: boolean
  push_preview: boolean
  whatsapp_secrets: { app_secret: string; verify_token: string } | null
}

/** Keeps the worker alive for `task` after the response where supported. */
async function runInBackground(task: Promise<unknown>) {
  const runtime = (globalThis as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } }).EdgeRuntime
  if (runtime?.waitUntil) runtime.waitUntil(task)
  else await task
}

/** Reads at most MAX_BODY_BYTES: this URL is public and the length header is optional. */
async function readBody(req: Request): Promise<Uint8Array | null> {
  const chunks: Uint8Array[] = []
  let size = 0
  for await (const chunk of req.body ?? []) {
    size += chunk.byteLength
    if (size > MAX_BODY_BYTES) return null
    chunks.push(chunk)
  }
  const out = new Uint8Array(size)
  let offset = 0
  for (const chunk of chunks) {
    out.set(chunk, offset)
    offset += chunk.byteLength
  }
  return out
}

async function rpc(db: SupabaseClient, name: string, args: Record<string, unknown>) {
  const { data, error } = await db.rpc(name, args)
  if (error) throw new Error(`${name}: ${error.code ?? ''} ${error.message}`)
  return data
}

/** Stores one event. Returns the push to send, if any. */
async function store(db: SupabaseClient, channel: Channel, event: WhatsAppEvent): Promise<(() => Promise<unknown>) | null> {
  switch (event.kind) {
    case 'status':
      await rpc(db, 'whatsapp_apply_status', {
        p_channel_id: channel.id, p_wamid: event.wamid, p_status: event.status,
        p_error_code: event.errorCode, p_error_text: event.errorText,
      })
      return null
    case 'reaction':
      await rpc(db, 'whatsapp_ingest_reaction', {
        p_channel_id: channel.id, p_target_wamid: event.targetWamid,
        p_emoji: event.emoji, p_timestamp: event.timestamp,
      })
      return null
    case 'user_change':
      await rpc(db, 'whatsapp_change_user', {
        p_channel_id: channel.id, p_previous_user_id: event.previousUserId, p_previous_wa_id: event.previousWaId,
        p_new_user_id: event.newUserId, p_new_wa_id: event.newWaId,
      })
      return null
    case 'message': {
      const rows = await rpc(db, 'whatsapp_ingest_message', {
        p_channel_id: channel.id, p_wamid: event.wamid, p_type: event.type, p_timestamp: event.timestamp,
        p_wa_user_id: event.userId, p_wa_id: event.waId, p_username: event.username,
        p_profile_name: event.profileName, p_body: event.body, p_reply_to: event.replyTo,
        p_media_id: event.mediaId, p_mime_type: event.mimeType, p_file_name: event.fileName,
        p_payload: event.payload,
      }) as { message_id: string; conversation_id: string; inserted: boolean; display_name: string | null }[]
      const row = rows?.[0]
      return row?.inserted ? () => push(db, channel, event, row) : null
    }
  }
}

async function push(
  db: SupabaseClient,
  channel: Channel,
  event: MessageEvent,
  row: { message_id: string; conversation_id: string; display_name: string | null },
) {
  const badge = await getOpenInboxCount(db, channel.company_id)
  return notifyUsers(db, channel.company_id, 'whatsapp', (locale) => ({
    title: row.display_name ?? 'WhatsApp',
    // Without preview the lock screen only says who wrote and what kind it is.
    body: pushBody(channel.push_preview ? event : { type: event.type === 'text' ? 'unsupported' : event.type, body: null, fileName: null }, locale),
    badge,
    group: row.conversation_id,
    tag: row.message_id,
    link: `/inbox?conversation=${row.conversation_id}`,
    data: { type: 'whatsapp', conversation_id: row.conversation_id, message_id: row.message_id },
  }))
}

Deno.serve(async (req) => {
  const url = new URL(req.url)
  const channelId = url.searchParams.get('channel') ?? ''
  if (!UUID_RE.test(channelId)) return new Response('Not found', { status: 404 })
  if (req.method !== 'GET' && req.method !== 'POST') return new Response('Method not allowed', { status: 405 })

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
  const { data, error } = await db
    .from('whatsapp_channels')
    .select('id, company_id, phone_number_id, enabled, push_preview, whatsapp_secrets(app_secret, verify_token)')
    .eq('id', channelId)
    .maybeSingle()
  if (error) {
    console.error('[whatsapp-webhook] channel lookup failed:', error.message)
    return new Response('Temporarily unavailable', { status: 500 })
  }
  const channel = data as unknown as Channel | null
  const secrets = channel?.whatsapp_secrets
  if (!channel || !secrets) return new Response('Not found', { status: 404 })

  if (req.method === 'GET') {
    const token = url.searchParams.get('hub.verify_token') ?? ''
    if (url.searchParams.get('hub.mode') !== 'subscribe' || !safeEqual(token, secrets.verify_token)) {
      return new Response('Forbidden', { status: 403 })
    }
    return new Response(url.searchParams.get('hub.challenge') ?? '', {
      headers: { 'Content-Type': 'text/plain' },
    })
  }

  const raw = await readBody(req)
  if (!raw) return new Response('Payload too large', { status: 413 })
  if (!await verifySignature(secrets.app_secret, raw, req.headers.get('x-hub-signature-256'))) {
    console.warn(`[whatsapp-webhook] invalid signature for channel ${channel.id}`)
    return new Response('Invalid signature', { status: 401 })
  }

  let body: unknown
  try {
    body = JSON.parse(new TextDecoder().decode(raw))
  } catch {
    return new Response('Invalid JSON', { status: 400 })
  }
  if (!channel.enabled || !whatsappEnabled()) return new Response('OK')

  // An account can hold several numbers; only this channel's is ours.
  const events = parseWebhook(body).filter((e) => e.phoneNumberId === channel.phone_number_id)
  const pushes: (() => Promise<unknown>)[] = []
  let failed = 0
  // One after the other: keeps the order of a batch, and one bad event does
  // not keep the rest from being stored.
  for (const event of events) {
    try {
      const notify = await store(db, channel, event)
      if (notify) pushes.push(notify)
    } catch (err) {
      failed++
      console.error('[whatsapp-webhook] store failed:', err instanceof Error ? err.message : err)
    }
  }
  await db.from('whatsapp_channels').update({ last_webhook_at: new Date().toISOString() }).eq('id', channel.id)

  // Push for what was stored even if another event failed: the redelivery
  // finds these messages already there and stays silent about them.
  await runInBackground((async () => {
    for (const notify of pushes) {
      try {
        await notify()
      } catch (err) {
        console.warn('[whatsapp-webhook] push failed:', err instanceof Error ? err.message : err)
      }
    }
  })())

  return failed > 0 ? new Response('Not everything was stored', { status: 500 }) : new Response('OK')
})
