/** Webhook authenticity: Meta signs the raw request body with the app secret. */

const encoder = new TextEncoder()

export async function hmacSha256Hex(secret: string, data: string | Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey(
    'raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'],
  )
  const bytes = typeof data === 'string' ? encoder.encode(data) : data
  const mac = await crypto.subtle.sign('HMAC', key, bytes as BufferSource)
  return Array.from(new Uint8Array(mac), (b) => b.toString(16).padStart(2, '0')).join('')
}

/** Compares without revealing through timing where two strings differ. */
export function safeEqual(a: string, b: string): boolean {
  const x = encoder.encode(a)
  const y = encoder.encode(b)
  let diff = x.length ^ y.length
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ (y[i % (y.length || 1)] ?? 0)
  return diff === 0
}

/** `header` is X-Hub-Signature-256 ("sha256=<hex>"), `rawBody` the untouched bytes. */
export async function verifySignature(
  appSecret: string,
  rawBody: Uint8Array,
  header: string | null,
): Promise<boolean> {
  if (!appSecret || !header?.startsWith('sha256=')) return false
  return safeEqual(header.slice('sha256='.length).toLowerCase(), await hmacSha256Hex(appSecret, rawBody))
}
