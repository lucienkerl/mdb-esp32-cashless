/**
 * whatsapp-channel — connect a company's WhatsApp number. Admins only.
 *
 * GET  → { available, channel: null | {..., has_credentials, token_expires_at, webhook_url, verify_token} }
 * POST { action: 'save', phone_number_id, waba_id, access_token?, app_secret?,
 *        token_expires_at?, enabled?, retention_days?, send_read_receipts?,
 *        push_preview?, auto_assign_machine? }
 *      Credentials left out keep their stored value. Nothing is stored unless
 *      Meta accepts them, which also keeps anyone from claiming a number that
 *      is not theirs.
 * POST { action: 'subscribe' } → have Meta deliver webhooks to the token's app
 *      (after the callback URL was entered in the Meta portal)
 * POST { action: 'test' }      → check the stored credentials
 *
 * Token and app secret are write-only: no response ever contains them.
 */
import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { resolveCaller, whatsappEnabled } from '../_shared/whatsapp/caller.ts'
import { accountHasNumber, fetchPhoneNumber, subscribeApp, type GraphResult } from '../_shared/whatsapp/client.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, apikey, x-client-info',
}
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

interface Secrets {
  access_token: string
  app_secret: string
  verify_token: string
  token_expires_at: string | null
}
interface Channel {
  id: string
  phone_number_id: string
  waba_id: string
  display_phone_number: string | null
  verified_name: string | null
  enabled: boolean
  retention_days: number
  send_read_receipts: boolean
  push_preview: boolean
  auto_assign_machine: boolean
  last_webhook_at: string | null
  whatsapp_secrets: Secrets | null
}

async function load(db: SupabaseClient, companyId: string): Promise<Channel | null> {
  const { data, error } = await db
    .from('whatsapp_channels')
    .select('id, phone_number_id, waba_id, display_phone_number, verified_name, enabled, retention_days, last_webhook_at, ' +
      'send_read_receipts, push_preview, auto_assign_machine, ' +
      'whatsapp_secrets(access_token, app_secret, verify_token, token_expires_at)')
    .eq('company_id', companyId)
    .order('created_at')
    .limit(1)
    .maybeSingle()
  if (error) throw error
  return data as unknown as Channel | null
}

function present(channel: Channel | null) {
  if (!channel) return null
  const { whatsapp_secrets: secrets, ...rest } = channel
  const base = (Deno.env.get('SUPABASE_PUBLIC_URL') || Deno.env.get('PUBLIC_SUPABASE_URL') ||
    Deno.env.get('SUPABASE_URL')!).replace(/\/$/, '')
  return {
    ...rest,
    has_credentials: !!secrets,
    token_expires_at: secrets?.token_expires_at ?? null,
    webhook_url: `${base}/functions/v1/whatsapp-webhook?channel=${channel.id}`,
    // Typed into the Meta portal by the same admin; only proves the URL.
    verify_token: secrets?.verify_token ?? null,
  }
}

const refused = (result: Exclude<GraphResult, { outcome: 'ok' }>) =>
  json({ error: result.outcome === 'rejected' ? 'meta_rejected' : 'meta_unreachable', message: result.message },
    result.outcome === 'rejected' ? 422 : 502)

const text = (v: unknown) => (typeof v === 'string' ? v.trim() : '')

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: cors })
  if (req.method !== 'GET' && req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405)

  try {
    const caller = await resolveCaller(req)
    if (!caller) return json({ error: 'unauthorized' }, 401)
    if (caller === 'no_company' || caller.role !== 'admin') return json({ error: 'forbidden' }, 403)
    const { db, companyId } = caller

    const current = await load(db, companyId)
    if (req.method === 'GET') return json({ available: whatsappEnabled(), channel: present(current) })
    if (!whatsappEnabled()) return json({ error: 'not_available' }, 403)

    const body = await req.json().catch(() => null) as Record<string, unknown> | null
    if (!body) return json({ error: 'invalid_json' }, 400)

    if (body.action === 'test' || body.action === 'subscribe') {
      const secrets = current?.whatsapp_secrets
      if (!current || !secrets) return json({ error: 'not_configured' }, 409)
      const result = body.action === 'test'
        ? await fetchPhoneNumber({ phoneNumberId: current.phone_number_id, accessToken: secrets.access_token }, secrets.app_secret)
        : await subscribeApp(secrets.access_token, current.waba_id)
      return result.outcome === 'ok' ? json({ ok: true }) : refused(result)
    }
    if (body.action !== 'save') return json({ error: 'unknown_action' }, 400)

    const phoneNumberId = text(body.phone_number_id) || current?.phone_number_id || ''
    const wabaId = text(body.waba_id) || current?.waba_id || ''
    const newToken = text(body.access_token)
    const accessToken = newToken || current?.whatsapp_secrets?.access_token || ''
    const appSecret = text(body.app_secret) || current?.whatsapp_secrets?.app_secret || ''
    if (!/^\d{1,32}$/.test(phoneNumberId)) return json({ error: 'invalid_phone_number_id' }, 400)
    if (!/^\d{1,32}$/.test(wabaId)) return json({ error: 'invalid_waba_id' }, 400)
    if (!accessToken || !appSecret) return json({ error: 'credentials_required' }, 400)

    const retentionDays = body.retention_days ?? current?.retention_days ?? 365
    if (!Number.isInteger(retentionDays) || (retentionDays as number) < 1 || (retentionDays as number) > 3650) {
      return json({ error: 'invalid_retention_days' }, 400)
    }
    // A new token has a new expiry, so the old date must not survive it.
    let expiresAt = newToken ? null : current?.whatsapp_secrets?.token_expires_at ?? null
    if (body.token_expires_at !== undefined) {
      const raw = body.token_expires_at
      if (raw !== null && (typeof raw !== 'string' || Number.isNaN(Date.parse(raw)))) {
        return json({ error: 'invalid_token_expires_at' }, 400)
      }
      expiresAt = raw === null ? null : new Date(raw as string).toISOString()
    }
    const enabled = typeof body.enabled === 'boolean' ? body.enabled : current?.enabled ?? false

    // Switching off must work even with an expired token.
    const credentialsChanged = !current?.whatsapp_secrets || phoneNumberId !== current.phone_number_id ||
      wabaId !== current.waba_id ||
      accessToken !== current.whatsapp_secrets.access_token || appSecret !== current.whatsapp_secrets.app_secret
    let phone: Record<string, unknown> = {}
    if (enabled || credentialsChanged) {
      const result = await fetchPhoneNumber({ phoneNumberId, accessToken }, appSecret)
      if (result.outcome !== 'ok') return refused(result)
      const owned = await accountHasNumber(accessToken, wabaId, phoneNumberId)
      if (owned.outcome !== 'ok') return refused(owned)
      phone = result.data
    }

    const flag = (key: 'send_read_receipts' | 'push_preview' | 'auto_assign_machine') =>
      typeof body[key] === 'boolean' ? body[key] : current?.[key] ?? true
    const row = {
      send_read_receipts: flag('send_read_receipts'), push_preview: flag('push_preview'),
      auto_assign_machine: flag('auto_assign_machine'),
      company_id: companyId, phone_number_id: phoneNumberId, waba_id: wabaId, enabled,
      retention_days: retentionDays, updated_at: new Date().toISOString(),
      display_phone_number: text(phone.display_phone_number) || current?.display_phone_number || null,
      verified_name: text(phone.verified_name) || current?.verified_name || null,
    }
    const { data: saved, error: saveError } = current
      ? await db.from('whatsapp_channels').update(row).eq('id', current.id).select('id').single()
      : await db.from('whatsapp_channels').insert(row).select('id').single()
    if (saveError?.code === '23505') return json({ error: 'number_already_connected' }, 409)
    if (saveError) throw saveError

    const { error: secretError } = await db.from('whatsapp_secrets').upsert({
      channel_id: saved.id, access_token: accessToken, app_secret: appSecret, token_expires_at: expiresAt,
      verify_token: current?.whatsapp_secrets?.verify_token ?? crypto.randomUUID().replaceAll('-', ''),
      updated_at: new Date().toISOString(),
    })
    if (secretError) throw secretError

    return json({ channel: present(await load(db, companyId)) })
  } catch (err) {
    console.error('[whatsapp-channel]', (err as Error)?.message ?? err)
    return json({ error: 'internal_error' }, 500)
  }
})
