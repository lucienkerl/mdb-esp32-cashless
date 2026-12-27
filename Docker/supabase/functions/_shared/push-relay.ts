/**
 * Client for the VMflow Push Relay (push-vmflow.kerl-handel.de).
 *
 * A self-hosted server without its own Apple/Firebase keys sends app pushes
 * through the relay. The app registers its token with the relay and gives
 * this server only a `relay_device_id` plus RFC 8291 keys (p256dh/auth);
 * web-push.ts encrypts each push for the device and hands the relay the
 * ciphertext. The relay never sees the content.
 *
 * Every request is signed with this server's Ed25519 key
 * (PUSH_RELAY_PRIVATE_KEY, created by Docker/push-relay.sh). Contract:
 * docs/push-relay.md and docs/api.md in the relay repo.
 */

export interface RelayConfig {
  /** e.g. https://push-vmflow.kerl-handel.de */
  url: string
  /** srv_…, empty while the server is not registered yet. */
  serverId: string
  /** Ed25519 private key, PKCS#8 DER, base64 or base64url. */
  privateKey: string
}

export interface RelayMessage {
  device_id: string
  ciphertext: string
  badge?: number
  group?: string
  collapse_id?: string
  channel?: string
  priority?: 'high' | 'normal'
  ttl?: number
}

export type RelayStatus = 'ok' | 'gone' | 'limited' | 'error'

export const DEFAULT_RELAY_URL = 'https://push-vmflow.kerl-handel.de'
const MAX_BATCH = 500

/** Relay settings from the environment; null when the server does not use the relay. */
export function relayConfigFromEnv(env: (k: string) => string | undefined = (k) => Deno.env.get(k)): RelayConfig | null {
  if ((env('PUSH_RELAY_DISABLED') ?? '').toLowerCase() === 'true') return null
  const privateKey = (env('PUSH_RELAY_PRIVATE_KEY') ?? '').trim()
  if (!privateKey) return null
  return {
    url: (env('PUSH_RELAY_URL') || DEFAULT_RELAY_URL).trim().replace(/\/+$/, ''),
    serverId: (env('PUSH_RELAY_SERVER_ID') ?? '').trim(),
    privateKey,
  }
}

/** Ready to send: key and server id present. */
export function relayReady(cfg: RelayConfig | null): boolean {
  return !!cfg && !!cfg.serverId
}

function b64ToBytes(s: string): Uint8Array<ArrayBuffer> {
  const std = s.replace(/-/g, '+').replace(/_/g, '/').replace(/\s/g, '')
  const raw = atob(std + '='.repeat((4 - (std.length % 4)) % 4))
  return Uint8Array.from(raw, (c) => c.charCodeAt(0))
}

export function bytesToB64url(bytes: Uint8Array): string {
  let s = ''
  for (const b of bytes) s += String.fromCharCode(b)
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

let _key: { source: string; key: CryptoKey } | null = null

async function signingKey(cfg: RelayConfig): Promise<CryptoKey> {
  if (_key?.source === cfg.privateKey) return _key.key
  const key = await crypto.subtle.importKey('pkcs8', b64ToBytes(cfg.privateKey), { name: 'Ed25519' }, false, ['sign'])
  _key = { source: cfg.privateKey, key }
  return key
}

export async function signText(cfg: RelayConfig, text: string): Promise<string> {
  const sig = await crypto.subtle.sign({ name: 'Ed25519' }, await signingKey(cfg), new TextEncoder().encode(text))
  return bytesToB64url(new Uint8Array(sig))
}

async function sha256Hex(text: string): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)))
  return [...d].map((b) => b.toString(16).padStart(2, '0')).join('')
}

/** The string a request signature covers. Pure, shared with the relay's tests. */
export function signingString(method: string, pathAndQuery: string, ts: string, bodySha256Hex: string): string {
  return `${method.toUpperCase()}\n${pathAndQuery}\n${ts}\n${bodySha256Hex}`
}

export function challengeMessage(serverId: string, nonce: string): string {
  return `vmflow-push-relay-challenge\n${serverId}\n${nonce}`
}

/** Signed fetch against the relay. */
export async function relayFetch(
  cfg: RelayConfig,
  method: string,
  path: string,
  body?: unknown,
  fetchFn: typeof fetch = fetch,
): Promise<Response> {
  const raw = body === undefined ? '' : JSON.stringify(body)
  const ts = String(Math.floor(Date.now() / 1000))
  const sig = await signText(cfg, signingString(method, path, ts, await sha256Hex(raw)))
  return fetchFn(`${cfg.url}${path}`, {
    method,
    headers: {
      'content-type': 'application/json',
      authorization: `VMflow-Sig server=${cfg.serverId}, ts=${ts}, sig=${sig}`,
      'x-vmflow-version': Deno.env.get('VMFLOW_VERSION') ?? '',
    },
    body: body === undefined ? undefined : raw,
    signal: AbortSignal.timeout(20_000),
  })
}

/**
 * Sends encrypted pushes in batches of 500. Returns a status per device id.
 * A refused request (blocked, paused, bad key) marks its whole batch 'error'
 * and logs the relay's reason once.
 */
export async function sendRelayBatch(
  cfg: RelayConfig,
  messages: RelayMessage[],
  fetchFn: typeof fetch = fetch,
): Promise<Map<string, RelayStatus>> {
  const out = new Map<string, RelayStatus>()
  for (let i = 0; i < messages.length; i += MAX_BATCH) {
    const chunk = messages.slice(i, i + MAX_BATCH)
    try {
      const resp = await relayFetch(cfg, 'POST', '/v1/push', { messages: chunk }, fetchFn)
      const body = await resp.json().catch(() => ({})) as {
        results?: { device_id: string; status: RelayStatus }[]
        error?: { code?: string; message?: string; reason?: string }
      }
      if (!resp.ok || !Array.isArray(body.results)) {
        const e = body.error ?? {}
        console.warn(`[push-relay] ${resp.status} ${e.code ?? ''}: ${e.message ?? ''}${e.reason ? ` (${e.reason})` : ''}`)
        for (const m of chunk) out.set(m.device_id, 'error')
        continue
      }
      for (const r of body.results) out.set(r.device_id, r.status)
      const limited = body.results.filter((r) => r.status === 'limited').length
      if (limited) console.warn(`[push-relay] ${limited} push(es) over the relay limit, retry after ${resp.headers.get('retry-after') ?? '?'}s`)
    } catch (err) {
      console.warn('[push-relay] request failed:', err)
      for (const m of chunk) out.set(m.device_id, 'error')
    }
  }
  return out
}

/** GET /v1/servers/me — this server's status, limits and usage at the relay. */
export async function relayServerStatus(cfg: RelayConfig, fetchFn: typeof fetch = fetch): Promise<{ ok: boolean; status: number; body: unknown }> {
  const resp = await relayFetch(cfg, 'GET', '/v1/servers/me', undefined, fetchFn)
  return { ok: resp.ok, status: resp.status, body: await resp.json().catch(() => null) }
}
