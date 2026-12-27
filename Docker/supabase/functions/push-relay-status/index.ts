import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { relayConfigFromEnv, relayFetch, relayReady, relayServerStatus } from '../_shared/push-relay.ts'

/**
 * push-relay-status — admin only.
 *
 * POST { action: 'verify' } → asks the relay to repeat the ownership check of a
 *   pending server (after DNS or the reverse proxy was fixed), then answers like GET.
 * GET → how this server sends app pushes, for Settings → "Push for the apps":
 *   { mode: 'own_keys' | 'relay' | 'relay_unregistered' | 'none',
 *     own: { ios, android }, relay: { url, server_id, status… } | null }
 * `relay.status` is the relay's own answer (GET /v1/servers/me): active,
 * pending, blocked, limits and today's usage. docs/push-relay.md
 */
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, apikey, x-client-info',
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: cors })
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
  if (req.method !== 'GET' && req.method !== 'POST') return json({ error: 'method not allowed' }, 405)

  try {
    const adminClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const token = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '') ?? ''
    const { data: { user }, error: userError } = await adminClient.auth.getUser(token)
    if (userError || !user) return json({ error: 'unauthorized' }, 401)
    const { data: membership } = await adminClient
      .from('organization_members')
      .select('role')
      .eq('user_id', user.id)
      .maybeSingle()
    if (membership?.role !== 'admin') return json({ error: 'admin role required' }, 403)

    const env = (k: string) => !!Deno.env.get(k)
    const own = {
      ios: env('APNS_KEY_ID') && env('APNS_TEAM_ID') && env('APNS_PRIVATE_KEY') && env('APNS_TOPIC'),
      android: env('FCM_SERVICE_ACCOUNT_JSON'),
    }
    const cfg = relayConfigFromEnv()
    const { count } = await adminClient
      .from('push_subscriptions')
      .select('id', { count: 'exact', head: true })
      .eq('delivery', 'relay')

    if (!relayReady(cfg)) {
      return json({
        mode: own.ios || own.android ? 'own_keys' : cfg ? 'relay_unregistered' : 'none',
        own,
        relay: cfg ? { url: cfg.url, server_id: null, devices_here: count ?? 0 } : null,
      })
    }

    const ready = cfg!
    let status: unknown = null
    let error: string | null = null
    try {
      const body = req.method === 'POST' ? await req.json().catch(() => ({})) as { action?: string } : {}
      if (body.action === 'verify') await relayFetch(ready, 'POST', '/v1/servers/me/verify', {})
      const r = await relayServerStatus(ready)
      if (r.ok) status = r.body
      else error = (r.body as { error?: { code?: string } })?.error?.code ?? `http_${r.status}`
    } catch (e) {
      error = 'unreachable'
      console.warn('[push-relay-status]', e)
    }
    return json({
      mode: own.ios && own.android ? 'own_keys' : 'relay',
      own,
      relay: { url: ready.url, server_id: ready.serverId, devices_here: count ?? 0, status, error },
    })
  } catch (err) {
    console.error('[push-relay-status]', err)
    return json({ error: err instanceof Error ? err.message : String(err) }, 500)
  }
})
