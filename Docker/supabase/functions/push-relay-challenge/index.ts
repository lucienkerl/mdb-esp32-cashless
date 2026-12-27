import { challengeMessage, relayConfigFromEnv, signText } from '../_shared/push-relay.ts'

/**
 * push-relay-challenge — public, no login.
 *
 * GET ?server_id=srv_…&nonce=…  →  { server_id, nonce, signature }
 *
 * The VMflow Push Relay calls this while a server registers (and on
 * recover) to check that whoever holds PUSH_RELAY_PRIVATE_KEY also runs the
 * server at this URL. The signature covers
 * "vmflow-push-relay-challenge\n<server_id>\n<nonce>" only, so it cannot be
 * reused for anything else. docs/push-relay.md
 */
Deno.serve((req) => {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } })
  if (req.method !== 'GET') return json({ error: 'method not allowed' }, 405)

  const cfg = relayConfigFromEnv()
  if (!cfg) return json({ error: 'push relay not configured' }, 404)

  const url = new URL(req.url)
  const serverId = url.searchParams.get('server_id') ?? ''
  const nonce = url.searchParams.get('nonce') ?? ''
  if (!/^srv_[A-Za-z0-9_-]{4,64}$/.test(serverId) || !/^[A-Za-z0-9_-]{16,128}$/.test(nonce)) {
    return json({ error: 'bad server_id or nonce' }, 400)
  }
  // Once registered, answer only for our own id. While registering the id is
  // not in the environment yet, so any id is signed.
  if (cfg.serverId && cfg.serverId !== serverId) return json({ error: 'unknown server_id' }, 409)

  return signText(cfg, challengeMessage(serverId, nonce))
    .then((signature) => json({ server_id: serverId, nonce, signature }))
    .catch((err) => {
      console.error('[push-relay-challenge]', err)
      return json({ error: 'signing failed' }, 500)
    })
})
