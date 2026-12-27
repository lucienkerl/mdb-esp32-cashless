import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { parseCapabilities } from '../_shared/push-capabilities.ts'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, DELETE, OPTIONS',
}

function isB64url(v: unknown, min: number, max: number): v is string {
  return typeof v === 'string' && v.length >= min && v.length <= max && /^[A-Za-z0-9_-]+={0,2}$/.test(v)
}

Deno.serve(async (req) => {
  // Handle CORS preflight
  if (req.method === 'OPTIONS') {
    return new Response(null, { headers: corsHeaders })
  }

  try {
    const adminClient = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    )

    // Verify user identity
    const token = req.headers.get('Authorization')?.replace('Bearer ', '') ?? ''
    const { data: { user }, error: userError } = await adminClient.auth.getUser(token)
    if (userError || !user) {
      return new Response(JSON.stringify({ error: 'Unauthorized' }), {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const body = await req.json()

    if (req.method === 'POST') {
      const userAgent = req.headers.get('User-Agent') ?? null
      // Which push types the app understands; missing = an app from before
      // that, which only gets the old types (_shared/push-capabilities.ts).
      const capabilities = parseCapabilities(body.capabilities)

      if (body.relay_device_id) {
        // Native app reached through the VMflow Push Relay: the app registered
        // its token with the relay and hands over only the relay's device id
        // and the keys this server encrypts each push with
        // (_shared/push-relay.ts, docs/push-relay.md).
        const deviceId = String(body.relay_device_id)
        const p256dh = body.keys?.p256dh
        const auth = body.keys?.auth
        if (!/^dev_[A-Za-z0-9_-]{8,64}$/.test(deviceId) || !isB64url(p256dh, 80, 100) || !isB64url(auth, 16, 32)) {
          return new Response(JSON.stringify({ error: 'Missing or invalid relay_device_id or keys' }), {
            status: 400,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          })
        }
        const platform = body.platform === 'ios' ? 'ios' : 'android'

        // One binding is one device: whoever registered it before loses it
        // (same rule as the token takeover below).
        const { error: takeoverError } = await adminClient
          .from('push_subscriptions')
          .delete()
          .eq('relay_device_id', deviceId)
        if (takeoverError) throw takeoverError

        const { error } = await adminClient
          .from('push_subscriptions')
          .insert({
            user_id: user.id,
            platform,
            delivery: 'relay',
            relay_device_id: deviceId,
            p256dh,
            auth,
            user_agent: userAgent,
            apns_topic: body.bundle_id ?? null,
            capabilities,
          })
        if (error) throw error
      } else if (body.fcm_token) {
        // Native registration (iOS/Android via APNs/FCM).
        // Uses delete+insert instead of upsert because the unique index on
        // (user_id, fcm_token) is a PARTIAL index (WHERE fcm_token IS NOT NULL)
        // and PostgREST's upsert cannot match partial indexes.
        const platform = body.platform === 'ios' ? 'ios' : 'android'

        // Remove existing subscription for this token (if any).
        // Uses delete+insert instead of upsert because the unique index on
        // (user_id, fcm_token) is a PARTIAL index (WHERE fcm_token IS NOT NULL)
        // and PostgREST's upsert cannot match partial indexes.
        //
        // For EVERY user, not just this one: the token is this device. If
        // someone else was signed in on it before (possibly from another
        // company on this server) and never signed out properly, the device
        // would keep receiving their customers' messages.
        const { error: takeoverError } = await adminClient
          .from('push_subscriptions')
          .delete()
          .eq('fcm_token', body.fcm_token)
        if (takeoverError) throw takeoverError

        const { error } = await adminClient
          .from('push_subscriptions')
          .insert({
            user_id: user.id,
            fcm_token: body.fcm_token,
            platform,
            user_agent: userAgent,
            apns_topic: body.bundle_id ?? null,
            capabilities,
          })

        if (error) throw error
      } else {
        // Web registration (existing VAPID flow)
        const { endpoint, keys } = body
        if (!endpoint || !keys?.p256dh || !keys?.auth) {
          return new Response(JSON.stringify({ error: 'Missing endpoint or keys' }), {
            status: 400,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          })
        }

        // Same as above: one browser, one recipient.
        const { error: takeoverError } = await adminClient
          .from('push_subscriptions')
          .delete()
          .eq('endpoint', endpoint)
          .neq('user_id', user.id)
        if (takeoverError) throw takeoverError

        const { error } = await adminClient
          .from('push_subscriptions')
          .upsert(
            {
              user_id: user.id,
              endpoint,
              p256dh: keys.p256dh,
              auth: keys.auth,
              platform: 'web',
              user_agent: userAgent,
              capabilities,
            },
            { onConflict: 'user_id,endpoint' },
          )

        if (error) throw error
      }

      return new Response(JSON.stringify({ ok: true }), {
        status: 201,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    if (req.method === 'DELETE') {
      // Unregister push subscription
      if (body.relay_device_id) {
        const { error } = await adminClient
          .from('push_subscriptions')
          .delete()
          .eq('user_id', user.id)
          .eq('relay_device_id', String(body.relay_device_id))

        if (error) throw error
      } else if (body.fcm_token) {
        // Native unregistration
        const { error } = await adminClient
          .from('push_subscriptions')
          .delete()
          .eq('user_id', user.id)
          .eq('fcm_token', body.fcm_token)

        if (error) throw error
      } else {
        // Web unregistration
        const { endpoint } = body
        if (!endpoint) {
          return new Response(JSON.stringify({ error: 'Missing endpoint or fcm_token' }), {
            status: 400,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          })
        }

        const { error } = await adminClient
          .from('push_subscriptions')
          .delete()
          .eq('user_id', user.id)
          .eq('endpoint', endpoint)

        if (error) throw error
      }

      return new Response(JSON.stringify({ ok: true }), {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    return new Response(JSON.stringify({ error: 'Method not allowed' }), {
      status: 405,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  } catch (err) {
    return new Response(JSON.stringify({ error: (err as Error)?.message ?? String(err) }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})
