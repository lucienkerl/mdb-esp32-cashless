import { assert, assertEquals } from 'jsr:@std/assert'
import {
  bytesToB64url,
  challengeMessage,
  relayConfigFromEnv,
  relayFetch,
  relayReady,
  sendRelayBatch,
  signingString,
  signText,
} from './push-relay.ts'
import { encryptPayload, relayPlaintext } from './web-push.ts'

async function newKey() {
  const kp = await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']) as CryptoKeyPair
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey('pkcs8', kp.privateKey))
  return { privateKey: bytesToB64url(pkcs8), publicKey: kp.publicKey }
}

function b64urlBytes(s: string): Uint8Array<ArrayBuffer> {
  const std = s.replace(/-/g, '+').replace(/_/g, '/')
  return Uint8Array.from(atob(std + '='.repeat((4 - (std.length % 4)) % 4)), (c) => c.charCodeAt(0))
}

Deno.test('relay config: off without key or when disabled, default URL', () => {
  const env = (vals: Record<string, string>) => (k: string) => vals[k]
  assertEquals(relayConfigFromEnv(env({})), null)
  assertEquals(relayConfigFromEnv(env({ PUSH_RELAY_PRIVATE_KEY: 'k', PUSH_RELAY_DISABLED: 'true' })), null)
  const cfg = relayConfigFromEnv(env({ PUSH_RELAY_PRIVATE_KEY: 'k', PUSH_RELAY_URL: 'https://r.example/' }))
  assertEquals(cfg, { url: 'https://r.example', serverId: '', privateKey: 'k' })
  assert(!relayReady(cfg), 'not ready before the server id is known')
  assertEquals(relayConfigFromEnv(env({ PUSH_RELAY_PRIVATE_KEY: 'k' }))?.url, 'https://push-vmflow.kerl-handel.de')
})

Deno.test('challenge signature verifies with the public key', async () => {
  const k = await newKey()
  const cfg = { url: 'https://r', serverId: '', privateKey: k.privateKey }
  const sig = await signText(cfg, challengeMessage('srv_abc', 'nonce123'))
  assert(await crypto.subtle.verify({ name: 'Ed25519' }, k.publicKey, b64urlBytes(sig), new TextEncoder().encode('vmflow-push-relay-challenge\nsrv_abc\nnonce123')))
})

Deno.test('signed request: header and signature over method, path, ts, body hash', async () => {
  const k = await newKey()
  const cfg = { url: 'https://r', serverId: 'srv_1', privateKey: k.privateKey }
  let seen: Request | null = null
  const fakeFetch = ((input: string, init: RequestInit) => {
    seen = new Request(input, init)
    return Promise.resolve(new Response('{}'))
  }) as unknown as typeof fetch
  await relayFetch(cfg, 'POST', '/v1/push', { a: 1 }, fakeFetch)
  const auth = seen!.headers.get('authorization')!
  const m = auth.match(/^VMflow-Sig server=(\S+), ts=(\d+), sig=(\S+)$/)!
  assertEquals(m[1], 'srv_1')
  const body = await seen!.text()
  const hash = [...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(body)))]
    .map((b) => b.toString(16).padStart(2, '0')).join('')
  const text = signingString('POST', '/v1/push', m[2], hash)
  assert(await crypto.subtle.verify({ name: 'Ed25519' }, k.publicKey, b64urlBytes(m[3]), new TextEncoder().encode(text)))
})

Deno.test('batch results; a refused batch counts as error, not gone', async () => {
  const k = await newKey()
  const cfg = { url: 'https://r', serverId: 'srv_1', privateKey: k.privateKey }
  const ok = (() => Promise.resolve(new Response(JSON.stringify({ results: [{ device_id: 'dev_a', status: 'ok' }, { device_id: 'dev_b', status: 'gone' }] })))) as unknown as typeof fetch
  const r = await sendRelayBatch(cfg, [{ device_id: 'dev_a', ciphertext: 'x' }, { device_id: 'dev_b', ciphertext: 'y' }], ok)
  assertEquals([...r], [['dev_a', 'ok'], ['dev_b', 'gone']])
  const blocked = (() => Promise.resolve(new Response(JSON.stringify({ error: { code: 'blocked' } }), { status: 403 }))) as unknown as typeof fetch
  const r2 = await sendRelayBatch(cfg, [{ device_id: 'dev_a', ciphertext: 'x' }], blocked)
  assertEquals(r2.get('dev_a'), 'error')
})

Deno.test('relay plaintext: no badge fields, long body shortened to fit the relay', async () => {
  const short = JSON.parse(new TextDecoder().decode(relayPlaintext({ title: 'T', body: 'B', badge: 3, badgeWithoutWhatsapp: 1, data: { type: 'sale' } })))
  assertEquals(short, { title: 'T', body: 'B', data: { type: 'sale' }, type: 'sale' })

  const long = relayPlaintext({ title: 'T', body: 'ü'.repeat(4000), image: 'https://x/y.png', data: { type: 'whatsapp' } })
  assert(long.length <= 2400)
  const parsed = JSON.parse(new TextDecoder().decode(long))
  assert(parsed.body.endsWith('…'))
  assertEquals(parsed.image, undefined)

  const kp = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits'])
  const pub = new Uint8Array(await crypto.subtle.exportKey('raw', kp.publicKey))
  const { body } = await encryptPayload(long, pub, crypto.getRandomValues(new Uint8Array(16)))
  assert(bytesToB64url(body).length <= 3400, 'ciphertext fits the relay limit')
})
