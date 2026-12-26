/**
 * Turns a WhatsApp webhook body into flat events. Pure, no I/O.
 *
 * Tolerant on purpose: Meta adds types and fields at any time. A message we do
 * not understand becomes type 'unsupported' instead of being dropped, and one
 * malformed entry never costs the others in the same batch. Text is cleaned of
 * NUL characters, which Postgres rejects — otherwise Meta would redeliver the
 * same poison message for a week.
 */

export type MessageType =
  | 'text' | 'image' | 'video' | 'audio' | 'voice' | 'document' | 'sticker'
  | 'location' | 'contacts' | 'unsupported'

export interface MessageEvent {
  kind: 'message'
  phoneNumberId: string
  wamid: string
  type: MessageType
  timestamp: string | null
  /** Business-scoped user id: always sent. */
  userId: string | null
  /** Phone number: missing when the customer hides it behind a username. */
  waId: string | null
  username: string | null
  profileName: string | null
  body: string | null
  replyTo: string | null
  mediaId: string | null
  mimeType: string | null
  fileName: string | null
  payload: Record<string, unknown> | null
}

export interface ReactionEvent {
  kind: 'reaction'
  phoneNumberId: string
  targetWamid: string
  /** null = the customer took the reaction back. */
  emoji: string | null
  timestamp: string | null
}

export interface StatusEvent {
  kind: 'status'
  phoneNumberId: string
  wamid: string
  status: string
  errorCode: number | null
  errorText: string | null
}

export interface UserChangeEvent {
  kind: 'user_change'
  phoneNumberId: string
  previousUserId: string | null
  previousWaId: string | null
  newUserId: string | null
  newWaId: string | null
}

export type WhatsAppEvent = MessageEvent | ReactionEvent | StatusEvent | UserChangeEvent

type Obj = Record<string, unknown>
const obj = (v: unknown): Obj => (v && typeof v === 'object' && !Array.isArray(v) ? v as Obj : {})
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : [])

function str(v: unknown, max = 4096): string | null {
  if (typeof v !== 'string' && typeof v !== 'number') return null
  // deno-lint-ignore no-control-regex
  const s = String(v).replace(/\u0000/g, '').slice(0, max)
  return s === '' ? null : s
}

function time(v: unknown): string | null {
  const seconds = Number(v)
  if (!Number.isFinite(seconds) || seconds <= 0) return null
  const d = new Date(seconds * 1000)
  return Number.isNaN(d.getTime()) ? null : d.toISOString()
}

/** jsonb rejects NUL as well, at any depth. */
function clean(v: unknown): Obj {
  return JSON.parse(JSON.stringify(v ?? {}, (_k, x) => (typeof x === 'string' ? x.replaceAll('\u0000', '') : x)))
}

const MEDIA = new Set(['image', 'video', 'audio', 'document', 'sticker'])

function parseMessage(phoneNumberId: string, m: Obj, contacts: Obj[]): WhatsAppEvent | null {
  const userId = str(m.from_user_id, 200)
  const waId = str(m.from, 40)
  const type = str(m.type, 40) ?? 'unknown'

  if (type === 'system') {
    const s = obj(m.system)
    const previousUserId = str(s.previous_user_id, 200)
    const newUserId = str(s.user_id, 200) ?? (userId !== previousUserId ? userId : null)
    const newWaId = str(s.wa_id, 40) ?? str(s.new_wa_id, 40)
    if (!newUserId && !newWaId) return null
    return {
      kind: 'user_change', phoneNumberId, previousUserId,
      previousWaId: waId !== newWaId ? waId : null, newUserId, newWaId,
    }
  }

  if (type === 'reaction') {
    const r = obj(m.reaction)
    const targetWamid = str(r.message_id, 512)
    if (!targetWamid) return null
    return { kind: 'reaction', phoneNumberId, targetWamid, emoji: str(r.emoji, 32), timestamp: time(m.timestamp) }
  }

  const wamid = str(m.id, 512)
  if (!wamid || (!userId && !waId)) return null

  // With a single contact it is the sender; otherwise match, never guess.
  const contact = contacts.find((c) =>
    (userId && c.user_id === userId) || (waId && c.wa_id === waId)
  ) ?? (contacts.length === 1 ? contacts[0] : {})
  const profile = obj(contact.profile)
  const content = obj(m[type])
  const event: MessageEvent = {
    kind: 'message', phoneNumberId, wamid, type: 'unsupported', timestamp: time(m.timestamp),
    userId, waId, username: str(profile.username, 100), profileName: str(profile.name, 200),
    body: null, replyTo: str(obj(m.context).id, 512),
    mediaId: null, mimeType: null, fileName: null, payload: null,
  }

  if (type === 'text') return { ...event, type: 'text', body: str(content.body, 65536) }

  if (MEDIA.has(type)) {
    const mediaId = str(content.id, 200)
    if (mediaId) {
      return {
        ...event,
        type: type === 'audio' && content.voice === true ? 'voice' : type as MessageType,
        body: str(content.caption), mediaId,
        mimeType: str(content.mime_type, 200), fileName: str(content.filename, 255),
        payload: type === 'sticker' ? { animated: content.animated === true } : null,
      }
    }
  }

  if (type === 'location') {
    return { ...event, type: 'location', body: str(content.name) ?? str(content.address), payload: clean(content) }
  }
  if (type === 'contacts') {
    const list = arr(m.contacts)
    return {
      ...event, type: 'contacts',
      body: str(obj(obj(list[0]).name).formatted_name, 200), payload: clean({ contacts: list }),
    }
  }

  // Answers to buttons and lists carry readable text.
  const reply = type === 'interactive' ? obj(content.button_reply ?? content.list_reply) : {}
  const text = type === 'button' ? str(content.text) : str(reply.title)
  if (text) return { ...event, type: 'text', body: text }

  return { ...event, payload: clean({ type, unsupported: m.unsupported, errors: m.errors }) }
}

export function parseWebhook(body: unknown): WhatsAppEvent[] {
  const out: WhatsAppEvent[] = []
  if (obj(body).object !== 'whatsapp_business_account') return out

  for (const entry of arr(obj(body).entry)) {
    for (const change of arr(obj(entry).changes)) {
      if (obj(change).field !== 'messages') continue
      const value = obj(obj(change).value)
      const phoneNumberId = str(obj(value.metadata).phone_number_id, 40)
      if (!phoneNumberId) continue
      const contacts = arr(value.contacts).map(obj)

      for (const m of arr(value.messages)) {
        const event = parseMessage(phoneNumberId, obj(m), contacts)
        if (event) out.push(event)
      }
      for (const raw of arr(value.statuses)) {
        const s = obj(raw)
        const wamid = str(s.id, 512)
        const status = str(s.status, 40)
        if (!wamid || !status) continue
        const error = obj(arr(s.errors)[0])
        const code = Number(error.code)
        out.push({
          kind: 'status', phoneNumberId, wamid, status,
          errorCode: Number.isInteger(code) && code > 0 && code < 2 ** 31 ? code : null,
          errorText: str(obj(error.error_data).details, 500) ?? str(error.title, 500),
        })
      }
    }
  }
  return out
}
