/**
 * WhatsApp chat rules shared by all clients. Pure, no I/O.
 *
 * Ported 1:1 to iOS (`Models/WhatsApp.swift`) and Android
 * (`data/WhatsAppLogic.kt`) with the same test cases — change all three
 * together. The server side of the contract: docs/integrations/whatsapp.md.
 */

export type MessageType =
  | 'text' | 'image' | 'video' | 'audio' | 'voice' | 'document' | 'sticker'
  | 'location' | 'contacts' | 'unsupported' | 'template'
export type SendStatus = 'sending' | 'sent' | 'delivered' | 'read' | 'played' | 'failed' | 'unknown'
export type MediaKind = 'image' | 'video' | 'voice' | 'document'

export interface WhatsAppConversation {
  id: string
  channel_id: string
  wa_user_id: string | null
  wa_id: string | null
  username: string | null
  profile_name: string | null
  custom_name: string | null
  machine_id: string | null
  status: 'open' | 'done'
  unread_count: number
  /** Put back on unread by a member; cleared when somebody opens the chat. */
  marked_unread?: boolean
  last_message_at: string | null
  last_message_preview: string | null
  last_message_type: MessageType | null
  last_message_direction: 'in' | 'out' | null
  last_inbound_at: string | null
}

export interface WhatsAppMessage {
  id: string
  conversation_id: string
  wamid: string | null
  client_id: string | null
  direction: 'in' | 'out'
  type: MessageType
  body: string | null
  reply_to_wamid: string | null
  reaction_in: string | null
  reaction_out: string | null
  media_path: string | null
  playback_path: string | null
  thumb_path: string | null
  mime_type: string | null
  file_name: string | null
  file_size: number | null
  duration_ms: number | null
  media_status: 'pending' | 'ready' | 'failed' | null
  status: SendStatus | null
  error_code: number | null
  error_text: string | null
  sent_by: string | null
  wa_timestamp: string
  created_at: string
  payload: Record<string, unknown> | null
}

// ── Limits ──────────────────────────────────────────────────────────────────

export const WINDOW_MS = 24 * 60 * 60 * 1000
export const MAX_TEXT = 4096
export const MAX_CAPTION = 1024
/** What the upload accepts. The worker shrinks images and videos to Meta's own limits. */
export const MAX_UPLOAD_BYTES = 100 * 1024 * 1024
export const MAX_VOICE_MS = 15 * 60 * 1000

// ── 24-hour window ──────────────────────────────────────────────────────────

/** Milliseconds left to answer freely; 0 = closed, only the customer can reopen it. */
export function windowLeftMs(lastInboundAt: string | null, now: number = Date.now()): number {
  if (!lastInboundAt) return 0
  const last = Date.parse(lastInboundAt)
  return Number.isNaN(last) ? 0 : Math.min(WINDOW_MS, Math.max(0, last + WINDOW_MS - now))
}

/** Only mention the window when it matters: closed, or less than 4 h left. */
export function windowNotice(leftMs: number): 'none' | 'closing' | 'closed' {
  if (leftMs <= 0) return 'closed'
  return leftMs < 4 * 60 * 60 * 1000 ? 'closing' : 'none'
}

// ── Conversations ───────────────────────────────────────────────────────────

type Named = Pick<WhatsAppConversation, 'custom_name' | 'profile_name' | 'username' | 'wa_id'>

export function conversationName(c: Named): string {
  return c.custom_name || c.profile_name || (c.username && `@${c.username}`) || (c.wa_id && formatPhone(c.wa_id)) || 'WhatsApp'
}

/**
 * "491701234567" → "+49 170 1234567": country code (1 digit for +1 and +7,
 * else 2), three digits, the rest. Same as the apps' `formatPhone`.
 */
export function formatPhone(waId: string): string {
  const digits = waId.replace(/\D/g, '')
  if (digits.length <= 6) return `+${digits}`
  const cc = digits.startsWith('1') || digits.startsWith('7') ? 1 : 2
  return `+${digits.slice(0, cc)} ${digits.slice(cc, cc + 3)} ${digits.slice(cc + 3)}`
}

/**
 * When a chat last moved, as the apps and WhatsApp show it: the time today,
 * "Yesterday", else the date.
 */
export function listTime(iso: string, locale: string, yesterday: string, now: number = Date.now()): string {
  const at = new Date(iso)
  const today = new Date(now)
  const midnight = new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime()
  if (at.getTime() >= midnight) return at.toLocaleTimeString(locale, { hour: '2-digit', minute: '2-digit' })
  if (at.getTime() >= midnight - 24 * 60 * 60 * 1000) return yesterday
  return at.toLocaleDateString(locale, { day: '2-digit', month: '2-digit', year: 'numeric' })
}

/** A first name for "Message to Erika"; null for a number or an @handle. */
export function firstName(name: string | null): string | null {
  if (!name || name.startsWith('@') || !/\p{L}/u.test(name)) return null
  return name.trim().split(/\s+/)[0] ?? null
}

/** "Open" also shows a done chat that has unread messages. Newest first. */
export function filterConversations(
  list: readonly WhatsAppConversation[],
  filter: 'open' | 'unread' | 'done' | 'all',
  query = '',
): WhatsAppConversation[] {
  const q = query.trim().toLowerCase()
  const digits = q.replace(/\D/g, '')
  return list
    .filter((c) => {
      if (filter === 'open' && c.status !== 'open' && !isUnread(c)) return false
      if (filter === 'unread' && !isUnread(c)) return false
      if (filter === 'done' && c.status !== 'done') return false
      if (!q) return true
      return [c.custom_name, c.profile_name, c.username, c.last_message_preview]
        .some(v => v?.toLowerCase().includes(q))
        // "0170 …" is how people type a number stored as 49170…
        || (digits.length >= 3 && !!c.wa_id?.includes(digits.replace(/^0+/, '')))
    })
    .sort((a, b) => (Date.parse(b.last_message_at ?? '') || 0) - (Date.parse(a.last_message_at ?? '') || 0)
      || a.id.localeCompare(b.id))
}

/** A chat counts as unread with unread messages or when somebody put it back on unread. */
export const isUnread = (c: Pick<WhatsAppConversation, 'unread_count' | 'marked_unread'>) =>
  c.unread_count > 0 || !!c.marked_unread

export function unreadChats(list: readonly Pick<WhatsAppConversation, 'unread_count' | 'marked_unread'>[]): number {
  return list.filter(isUnread).length
}

// ── Messages ────────────────────────────────────────────────────────────────

/**
 * Merges loaded pages, realtime rows and locally shown sends into one ordered
 * list. Same id or same client_id = same message; `incoming` wins, so the
 * server's row replaces the local placeholder.
 */
export function mergeMessages<T extends WhatsAppMessage>(current: readonly T[], incoming: readonly T[]): T[] {
  // A realtime update leaves out large columns that did not change (a long text
  // when only the status moves), so a new row goes on top of the known one.
  const known = new Map(current.map(m => [m.id, m]))
  incoming = incoming.map(m => ({ ...known.get(m.id), ...m }))
  const ids = new Set(incoming.map(m => m.id))
  const clientIds = new Set(incoming.map(m => m.client_id).filter(Boolean))
  return [...current.filter(m => !ids.has(m.id) && !(m.client_id && clientIds.has(m.client_id))), ...incoming]
    .sort((a, b) => Date.parse(a.wa_timestamp) - Date.parse(b.wa_timestamp)
      || Date.parse(a.created_at) - Date.parse(b.created_at)
      || a.id.localeCompare(b.id))
}

/** What the user sees under an own message. */
export function deliveryState(status: SendStatus | null): 'none' | 'waiting' | 'sent' | 'delivered' | 'read' | 'failed' | 'unknown' {
  switch (status) {
    case null: return 'none'
    case 'sending': return 'waiting'
    case 'played': return 'read'
    default: return status
  }
}

/** 131047 = the 24 h window closed meanwhile; trying again cannot help. A template needs no window. */
export function canRetry(m: Pick<WhatsAppMessage, 'direction' | 'status' | 'error_code'> & { type?: MessageType }, windowOpen: boolean): boolean {
  return m.direction === 'out' && (windowOpen || m.type === 'template') && (m.status === 'failed' || m.status === 'unknown')
}

/** An approved message template, as `whatsapp-send` `templates` lists it. */
export interface WhatsAppTemplate {
  name: string
  language: string
  category: string
  params: string[]
  named: boolean
  header: string | null
  body: string
  footer: string | null
  buttons: string[]
  supported: boolean
}

/** The text the customer will see, with the values filled in (empty ones left as {{…}}). */
export function templatePreview(t: WhatsAppTemplate, values: readonly string[]): string {
  const body = t.body.replace(/\{\{\s*([A-Za-z0-9_]+)\s*\}\}/g, (all, key: string) => {
    const v = values[t.params.indexOf(key)]?.trim()
    return v || all
  })
  return [t.header, body, t.footer].filter(Boolean).join('\n\n')
}

/** Meta's category decides the price: marketing costs about twice as much as utility. */
export function templateCostTier(category: string): 'marketing' | 'utility' | 'authentication' {
  return category === 'marketing' ? 'marketing' : category === 'authentication' ? 'authentication' : 'utility'
}

/** Newest message of the customer: what "read up to here" refers to. */
export function lastInboundId(messages: readonly WhatsAppMessage[]): string | null {
  let last: WhatsAppMessage | null = null
  for (const m of messages) {
    if (m.direction === 'in' && (!last || Date.parse(m.created_at) >= Date.parse(last.created_at))) last = m
  }
  return last?.id ?? null
}

/**
 * The message that arrived last, in either direction: how far a member has
 * read (`whatsapp_member_seen`). By arrival (`created_at`), like the server.
 */
export function lastArrivedId(messages: readonly WhatsAppMessage[]): string | null {
  let last: WhatsAppMessage | null = null
  for (const m of messages) {
    if (!last || Date.parse(m.created_at) >= Date.parse(last.created_at)) last = m
  }
  return last?.id ?? null
}

/** The file to play or show: the converted one when there is one. */
export function playablePath(m: Pick<WhatsAppMessage, 'playback_path' | 'media_path'>): string | null {
  return m.playback_path ?? m.media_path
}

// ── Who else is here ────────────────────────────────────────────────────────

export interface Presence {
  conversation_id: string
  user_id: string
  name: string
  state: 'viewing' | 'typing' | 'left'
  /** Local clock: when this was true. Never the server's time, clocks differ. */
  at: number
}

export const PRESENCE_BEAT_MS = 20_000
export const TYPING_BEAT_MS = 5_000
export const TYPING_IDLE_MS = 8_000
const VIEWING_FOR_MS = 45_000
const TYPING_FOR_MS = 12_000

/** Colleagues in this chat right now, those typing first. */
export function activeColleagues(list: readonly Presence[], conversationId: string, me: string | null, now: number): Presence[] {
  return list
    .filter(p => p.conversation_id === conversationId && p.user_id !== me && p.state !== 'left' && now - p.at < VIEWING_FOR_MS)
    .map(p => (p.state === 'typing' && now - p.at >= TYPING_FOR_MS ? { ...p, state: 'viewing' as const } : p))
    .sort((a, b) => Number(b.state === 'typing') - Number(a.state === 'typing') || a.name.localeCompare(b.name))
}

/** Whom to name: those typing if there are any, otherwise those who have the chat open. */
export function presenceLabel(active: readonly Presence[]): { state: 'typing' | 'viewing', names: string } | null {
  const first = active[0]
  if (!first || first.state === 'left') return null
  return { state: first.state, names: active.filter(p => p.state === first.state).map(p => p.name).join(', ') }
}

// ── Attachments ─────────────────────────────────────────────────────────────

/** GIF and SVG are no photos for WhatsApp; audio files go out as documents. */
export function mediaKind(mimeType: string): Exclude<MediaKind, 'voice'> {
  const type = mimeType.toLowerCase().split(';')[0]!.trim()
  if (type.startsWith('image/') && type !== 'image/gif' && type !== 'image/svg+xml') return 'image'
  return type.startsWith('video/') ? 'video' : 'document'
}

/** Storage object name: ASCII only, the real name travels in file_name. */
export function uploadName(fileName: string): string {
  const ext = /\.([a-z0-9]{1,8})$/i.exec(fileName)?.[1]?.toLowerCase()
  return ext ? `file.${ext}` : 'file'
}

export function uploadPath(companyId: string, clientId: string, fileName: string): string {
  return `${companyId}/outgoing/${clientId}/${uploadName(fileName)}`
}

// ── Display ─────────────────────────────────────────────────────────────────

/** 75_000 → "1:15" */
export function formatDuration(ms: number | null): string {
  const s = Math.max(0, Math.round((ms ?? 0) / 1000))
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`
}

/** 1_536 → "1.5 KB"; `decimal` is the locale's separator. */
export function formatBytes(bytes: number | null, decimal = '.'): string {
  if (!bytes || bytes < 0) return ''
  if (bytes < 1024) return `${bytes} B`
  const mb = bytes / 1024 / 1024
  const [n, unit] = mb >= 1 ? [mb, 'MB'] : [bytes / 1024, 'KB']
  return `${n >= 10 ? Math.round(n) : (Math.round(n * 10) / 10).toString().replace('.', decimal)} ${unit}`
}

export interface MessageLocation { latitude: number, longitude: number, name: string | null, address: string | null }

/** Customer-supplied: null unless the coordinates are real numbers on Earth. */
export function messageLocation(payload: Record<string, unknown> | null): MessageLocation | null {
  const latitude = payload?.latitude
  const longitude = payload?.longitude
  if (typeof latitude !== 'number' || typeof longitude !== 'number') return null
  if (Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return null
  const text = (v: unknown) => (typeof v === 'string' && v ? v : null)
  return { latitude, longitude, name: text(payload?.name), address: text(payload?.address) }
}

export interface MessageContact { name: string, phones: string[] }

export function messageContacts(payload: Record<string, unknown> | null): MessageContact[] {
  const list = Array.isArray(payload?.contacts) ? payload.contacts : []
  return list.map((c: any) => ({
    name: typeof c?.name?.formatted_name === 'string' ? c.name.formatted_name : '',
    phones: (Array.isArray(c?.phones) ? c.phones : [])
      .map((p: any) => p?.phone).filter((p: unknown): p is string => typeof p === 'string' && p !== ''),
  })).filter(c => c.name || c.phones.length)
}

/** Splits text into plain parts and http(s) links, so nothing is rendered as HTML. */
export function linkParts(text: string): { text: string, href: string | null }[] {
  const out: { text: string, href: string | null }[] = []
  let at = 0
  for (const m of text.matchAll(/https?:\/\/[^\s<>"]+/gi)) {
    const url = m[0].replace(/[.,;:!?)\]}'*_~]+$/, '')
    if (m.index > at) out.push({ text: text.slice(at, m.index), href: null })
    out.push({ text: url, href: url })
    at = m.index + url.length
  }
  if (at < text.length) out.push({ text: text.slice(at), href: null })
  return out
}

// ── Message info ────────────────────────────────────────────────────────────

/** Answer of `whatsapp_message_info`. */
export interface MessageInfo {
  id: string
  direction: 'in' | 'out'
  type: string
  wa_timestamp: string
  created_at: string
  status: string | null
  /** First time each delivery status came, outgoing only. */
  status_times: Partial<Record<'sent' | 'delivered' | 'read' | 'played' | 'failed' | 'unknown', string>>
  error_text: string | null
  sent_by: string | null
  /** Incoming: when someone in the team first saw it. */
  team_read_at: string | null
  /** Every member of the company; read_at null = not on screen yet. */
  members: { user_id: string, name: string, read_at: string | null }[]
}

export type InfoEvent = 'customerSent' | 'received' | 'written' | 'sent' | 'delivered' | 'read' | 'played' | 'failed' | 'unknown'

/** The times to list, oldest first. Statuses without a time (sent before times were kept) are left out. */
export function infoTimeline(info: MessageInfo): { event: InfoEvent, at: string }[] {
  const rows: { event: InfoEvent, at: string }[] = []
  if (info.direction === 'in') {
    rows.push({ event: 'customerSent', at: info.wa_timestamp }, { event: 'received', at: info.created_at })
  } else {
    rows.push({ event: 'written', at: info.created_at })
    for (const event of ['sent', 'delivered', 'read', 'played', 'failed', 'unknown'] as const) {
      const at = info.status_times?.[event]
      if (at) rows.push({ event, at })
    }
  }
  return rows.sort((a, b) => Date.parse(a.at) - Date.parse(b.at))
}

/** Who in the team has read it (earliest first) and who not yet; `me` goes first in each group. */
export function infoReaders(info: MessageInfo, me: string | null) {
  const mine = (a: { user_id: string }, b: { user_id: string }) => Number(b.user_id === me) - Number(a.user_id === me)
  const read = info.members.filter(m => m.read_at)
    .sort((a, b) => Date.parse(a.read_at!) - Date.parse(b.read_at!))
  const notYet = info.members.filter(m => !m.read_at).sort((a, b) => mine(a, b) || a.name.localeCompare(b.name))
  return { read, notYet }
}

/** The reaction bar, as in WhatsApp itself. Same lists in iOS `WhatsApp.quickReactions` and Android `WhatsAppLogic.QUICK_REACTIONS`. */
export const QUICK_REACTIONS = ['👍', '❤️', '😂', '😮', '😢', '🙏']
/** Behind the "+" of the reaction bar. */
export const MORE_REACTIONS = [
  '✅', '👌', '👏', '🙌', '🎉', '🔥', '💯', '💪', '😊', '😁', '😍', '🥳',
  '😅', '🤔', '👀', '🤝', '👋', '🤷', '😴', '😡', '❌', '⚠️', '⭐', '💚',
]
/** A double tap gives this one, or takes it back. */
export const QUICK_REACTION = '👍'
