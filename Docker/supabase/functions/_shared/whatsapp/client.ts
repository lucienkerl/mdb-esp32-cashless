/** Minimal WhatsApp Cloud API client. Never logs tokens or message content. */
import { hmacSha256Hex } from './signature.ts'

export const GRAPH_API_VERSION = 'v27.0'
const TIMEOUT_MS = 20_000

export interface WhatsAppCredentials {
  phoneNumberId: string
  accessToken: string
}

/** Who gets the message: the phone number when known, else the user id. */
export interface Recipient {
  waId: string | null
  userId: string | null
}

export type GraphResult =
  | { outcome: 'ok'; data: Record<string, unknown> }
  /** Meta refused: certainly not done. */
  | { outcome: 'rejected'; code: number | null; message: string }
  /** No usable answer: it may or may not have been done. Never retry a send blindly. */
  | { outcome: 'unknown'; message: string }

function graphBase(): string {
  // Overridable so tests can point to a stub server.
  return (globalThis.Deno?.env.get('WHATSAPP_GRAPH_URL') || 'https://graph.facebook.com').replace(/\/$/, '')
}

export async function graphRequest(
  accessToken: string,
  method: 'GET' | 'POST',
  path: string,
  body?: unknown,
  timeoutMs = TIMEOUT_MS,
): Promise<GraphResult> {
  let response: Response
  let data: Record<string, unknown> | null
  try {
    response = await fetch(`${graphBase()}/${GRAPH_API_VERSION}/${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${accessToken}`,
        ...(body === undefined || body instanceof FormData ? {} : { 'Content-Type': 'application/json' }),
      },
      body: body === undefined || body instanceof FormData ? body : JSON.stringify(body),
      signal: AbortSignal.timeout(timeoutMs),
    })
    data = await response.json().catch(() => null)
  } catch (err) {
    return { outcome: 'unknown', message: err instanceof Error ? err.name : 'network error' }
  }
  if (response.ok && data) return { outcome: 'ok', data }

  const error = data?.error as
    | { code?: number; message?: string; error_data?: { details?: string } }
    | undefined
  if (error && response.status < 500) {
    return {
      outcome: 'rejected',
      code: typeof error.code === 'number' ? error.code : null,
      message: (error.error_data?.details || error.message || `HTTP ${response.status}`).slice(0, 500),
    }
  }
  return { outcome: 'unknown', message: `HTTP ${response.status}` }
}

function addressed(to: Recipient): Record<string, unknown> {
  return {
    messaging_product: 'whatsapp',
    recipient_type: 'individual',
    ...(to.waId ? { to: to.waId } : { recipient: to.userId }),
  }
}

export function textMessage(
  to: Recipient,
  text: string,
  replyTo?: string | null,
): Record<string, unknown> {
  return {
    ...addressed(to),
    ...(replyTo ? { context: { message_id: replyTo } } : {}),
    type: 'text',
    text: { body: text, preview_url: true },
  }
}

/** `type` is Meta's: a voice note is an audio with voice = true. */
export function mediaMessage(
  to: Recipient,
  media: { type: 'image' | 'video' | 'voice' | 'document'; id: string; caption?: string | null; fileName?: string | null },
  replyTo?: string | null,
): Record<string, unknown> {
  const type = media.type === 'voice' ? 'audio' : media.type
  return {
    ...addressed(to),
    ...(replyTo ? { context: { message_id: replyTo } } : {}),
    type,
    [type]: {
      id: media.id,
      ...(media.type === 'voice' ? { voice: true } : media.caption ? { caption: media.caption } : {}),
      ...(media.type === 'document' && media.fileName ? { filename: media.fileName } : {}),
    },
  }
}

/** An empty emoji takes the reaction back. */
export function reactionMessage(to: Recipient, targetWamid: string, emoji: string): Record<string, unknown> {
  return { ...addressed(to), type: 'reaction', reaction: { message_id: targetWamid, emoji } }
}

export function sendMessage(creds: WhatsAppCredentials, message: unknown): Promise<GraphResult> {
  return graphRequest(creds.accessToken, 'POST', `${creds.phoneNumberId}/messages`, message)
}

export function sentMessageId(data: Record<string, unknown>): string | null {
  const id = (data.messages as { id?: unknown }[] | undefined)?.[0]?.id
  return typeof id === 'string' && id ? id : null
}

/** Uploads a file to Meta; `data.id` is what mediaMessage needs. Safe to repeat. */
export function uploadMedia(
  creds: WhatsAppCredentials, file: Blob, mimeType: string, fileName: string, timeoutMs: number,
): Promise<GraphResult> {
  const form = new FormData()
  form.set('messaging_product', 'whatsapp')
  form.set('type', mimeType)
  form.set('file', new File([file], fileName, { type: mimeType }))
  return graphRequest(creds.accessToken, 'POST', `${creds.phoneNumberId}/media`, form, timeoutMs)
}

/** Where to fetch an incoming file. The URL is valid for 5 minutes only. */
export function mediaInfo(creds: WhatsAppCredentials, mediaId: string): Promise<GraphResult> {
  return graphRequest(creds.accessToken, 'GET', `${encodeURIComponent(mediaId)}?phone_number_id=${creds.phoneNumberId}`)
}

/** The access token goes along with the download, so only to Meta's hosts. */
export function isMetaMediaUrl(raw: unknown): raw is string {
  let url: URL
  try {
    url = new URL(String(raw))
  } catch {
    return false
  }
  if (url.origin === new URL(graphBase()).origin) return true
  return url.protocol === 'https:' && /(^|\.)(fbsbx\.com|facebook\.com|fbcdn\.net|whatsapp\.net)$/.test(url.hostname)
}

/** Read receipt (blue ticks) for this and all earlier messages of the chat. */
export function markRead(creds: WhatsAppCredentials, wamid: string): Promise<GraphResult> {
  return graphRequest(creds.accessToken, 'POST', `${creds.phoneNumberId}/messages`, {
    messaging_product: 'whatsapp', status: 'read', message_id: wamid,
  })
}

/**
 * Checks token, phone number id AND app secret in one call: Meta rejects a
 * wrong appsecret_proof, so a mistyped secret shows up while setting up
 * instead of as webhooks that silently fail their signature check.
 */
export async function fetchPhoneNumber(creds: WhatsAppCredentials, appSecret: string): Promise<GraphResult> {
  const proof = await hmacSha256Hex(appSecret, creds.accessToken)
  return graphRequest(
    creds.accessToken, 'GET',
    `${creds.phoneNumberId}?fields=display_phone_number,verified_name&appsecret_proof=${proof}`,
  )
}

/** Does this number really belong to that WhatsApp Business account? */
export async function accountHasNumber(accessToken: string, wabaId: string, phoneNumberId: string): Promise<GraphResult> {
  const result = await graphRequest(accessToken, 'GET', `${wabaId}/phone_numbers?fields=id&limit=200`)
  if (result.outcome !== 'ok') return result
  const ids = Array.isArray(result.data.data) ? result.data.data.map((n: { id?: unknown }) => String(n?.id)) : []
  return ids.includes(phoneNumberId)
    ? result
    : { outcome: 'rejected', code: null, message: 'This phone number does not belong to the given WhatsApp Business account' }
}

/** Tells Meta to deliver this account's webhooks to the token's app. */
export function subscribeApp(accessToken: string, wabaId: string): Promise<GraphResult> {
  return graphRequest(accessToken, 'POST', `${wabaId}/subscribed_apps`)
}
