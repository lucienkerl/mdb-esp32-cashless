// One inbox for WhatsApp chats and the storefront's tickets (fault reports,
// feedback, product wishes). Pure helpers, unit-tested in __tests__/inbox.test.ts.
import { conversationName, isUnread, type WhatsAppConversation } from './whatsapp'

export { isUnread }

export type TicketType = 'problem' | 'feedback' | 'wish'
export type TicketStatus = 'new' | 'reviewed' | 'dismissed'
export type TicketSource = 'machine_feedback' | 'product_wishes'

export interface InboxTicket {
  id: string
  source: TicketSource
  type: TicketType
  message: string
  email: string | null
  status: TicketStatus
  created_at: string
  machine_id: string
  machine_name: string | null
}

export type InboxEntry =
  | { kind: 'chat', key: string, at: number, chat: WhatsAppConversation }
  | { kind: 'ticket', key: string, at: number, ticket: InboxTicket }

export type StatusFilter = 'open' | 'unread' | 'done' | 'all'
export type KindFilter = 'all' | 'whatsapp' | TicketType

/** `?ticket=` value; stable across reloads. */
export const ticketKey = (t: Pick<InboxTicket, 'source' | 'id'>) => `${t.source === 'product_wishes' ? 'w' : 'f'}-${t.id}`

export function inboxEntries(
  chats: readonly WhatsAppConversation[],
  tickets: readonly InboxTicket[],
  status: StatusFilter,
  kind: KindFilter,
  query = '',
): InboxEntry[] {
  const q = query.trim().toLowerCase()
  const digits = q.replace(/\D/g, '')
  const out: InboxEntry[] = []
  if (kind === 'all' || kind === 'whatsapp') {
    for (const c of chats) {
      // "Open" also shows a done chat that is unread.
      if (status === 'open' && c.status !== 'open' && !isUnread(c)) continue
      if (status === 'unread' && !isUnread(c)) continue
      if (status === 'done' && c.status !== 'done') continue
      if (q && ![c.custom_name, c.profile_name, c.username, c.last_message_preview].some(v => v?.toLowerCase().includes(q))
        // "0170 …" is how people type a number stored as 49170…
        && !(digits.length >= 3 && c.wa_id?.includes(digits.replace(/^0+/, '')))) continue
      out.push({ kind: 'chat', key: `c-${c.id}`, at: Date.parse(c.last_message_at ?? '') || 0, chat: c })
    }
  }
  if (kind !== 'whatsapp' && status !== 'unread') {
    for (const t of tickets) {
      if (kind !== 'all' && t.type !== kind) continue
      if (status === 'open' && t.status !== 'new') continue
      if (status === 'done' && t.status === 'new') continue
      if (q && ![t.message, t.machine_name, t.email].some(v => v?.toLowerCase().includes(q))) continue
      out.push({ kind: 'ticket', key: ticketKey(t), at: Date.parse(t.created_at) || 0, ticket: t })
    }
  }
  return out.sort((a, b) => b.at - a.at || a.key.localeCompare(b.key))
}

/** Open items per kind, for the filter chips and the sidebar. */
export function openCounts(chats: readonly WhatsAppConversation[], tickets: readonly InboxTicket[]) {
  const open = tickets.filter(t => t.status === 'new')
  const whatsapp = chats.filter(isUnread).length
  const n = { whatsapp, problem: 0, feedback: 0, wish: 0, all: 0 }
  for (const t of open) n[t.type]++
  n.all = whatsapp + open.length
  return n
}

// ── Avatars ─────────────────────────────────────────────────────────────────

/** "Anna Weber" → "AW", "+49 170…" → "+49", "@erika" → "E". */
export function initials(c: Parameters<typeof conversationName>[0]): string {
  const name = conversationName(c)
  if (name.startsWith('+')) return name.slice(0, 3)
  const words = name.replace(/^@/, '').split(/\s+/).filter(w => /\p{L}/u.test(w))
  if (!words.length) return name.slice(0, 1).toUpperCase()
  const first = [...words[0]!][0]!
  const last = words.length > 1 ? [...words.at(-1)!][0]! : ''
  return (first + last).toUpperCase()
}

// Light background + dark text, every pair above 4.5:1. Same customer, same colour.
const PALETTE = [
  'bg-blue-100 text-blue-800 dark:bg-blue-900/60 dark:text-blue-100',
  'bg-violet-100 text-violet-800 dark:bg-violet-900/60 dark:text-violet-100',
  'bg-pink-100 text-pink-800 dark:bg-pink-900/60 dark:text-pink-100',
  'bg-amber-100 text-amber-900 dark:bg-amber-900/60 dark:text-amber-100',
  'bg-teal-100 text-teal-800 dark:bg-teal-900/60 dark:text-teal-100',
  'bg-orange-100 text-orange-900 dark:bg-orange-900/60 dark:text-orange-100',
  'bg-sky-100 text-sky-900 dark:bg-sky-900/60 dark:text-sky-100',
  'bg-lime-100 text-lime-900 dark:bg-lime-900/60 dark:text-lime-100',
]
export function avatarClass(id: string): string {
  let h = 0
  for (const ch of id) h = (h * 31 + ch.charCodeAt(0)) >>> 0
  return PALETTE[h % PALETTE.length]!
}
