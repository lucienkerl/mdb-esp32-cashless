import { describe, expect, it } from 'vitest'
import { avatarClass, inboxEntries, initials, isUnread, openCounts, ticketKey, type InboxTicket } from '../inbox'
import type { WhatsAppConversation } from '../whatsapp'

const H = 3600_000
const ago = (ms: number) => new Date(Date.now() - ms).toISOString()
const chat = (o: Partial<WhatsAppConversation>): WhatsAppConversation => ({
  id: 'c', channel_id: 'ch', wa_user_id: 'DE.1', wa_id: '491701234567', username: null, profile_name: 'Anna Weber', custom_name: null,
  machine_id: null, status: 'open', unread_count: 0, last_message_at: ago(H), last_message_preview: 'hallo',
  last_message_type: 'text', last_message_direction: 'in', last_inbound_at: ago(H), ...o,
})
const ticket = (o: Partial<InboxTicket>): InboxTicket => ({
  id: 't', source: 'machine_feedback', type: 'problem', message: 'Münzer klemmt', email: null, status: 'new',
  created_at: ago(2 * H), machine_id: 'm', machine_name: 'Bahnhof', ...o,
})

describe('inbox', () => {
  const chats = [
    chat({ id: 'a', last_message_at: ago(1 * H), unread_count: 2 }),
    chat({ id: 'b', last_message_at: ago(3 * H), marked_unread: true, status: 'done' }),
    chat({ id: 'c', last_message_at: ago(5 * H), status: 'done' }),
  ]
  const tickets = [
    ticket({ id: 'p', created_at: ago(2 * H) }),
    ticket({ id: 'w', source: 'product_wishes', type: 'wish', message: 'Club-Mate', created_at: ago(4 * H) }),
    ticket({ id: 'old', status: 'reviewed', created_at: ago(6 * H) }),
  ]
  const keys = (...a: Parameters<typeof inboxEntries>) => inboxEntries(...a).map(e => e.key)

  it('merges chats and tickets newest first', () => {
    expect(keys(chats, tickets, 'open', 'all')).toEqual(['c-a', 'f-p', 'c-b', 'w-w'])
    expect(keys(chats, tickets, 'all', 'all')).toEqual(['c-a', 'f-p', 'c-b', 'w-w', 'c-c', 'f-old'])
  })

  it('a chat marked unread counts as unread, also when done', () => {
    expect(isUnread(chats[1]!)).toBe(true)
    expect(keys(chats, tickets, 'unread', 'all')).toEqual(['c-a', 'c-b'])
    expect(openCounts(chats, tickets)).toEqual({ whatsapp: 2, problem: 1, feedback: 0, wish: 1, all: 4 })
  })

  it('filters by kind and finds tickets by machine or text', () => {
    expect(keys(chats, tickets, 'open', 'whatsapp')).toEqual(['c-a', 'c-b'])
    expect(keys(chats, tickets, 'done', 'problem')).toEqual(['f-old'])
    expect(keys(chats, tickets, 'all', 'all', 'bahnhof')).toEqual(['f-p', 'w-w', 'f-old'])
    expect(keys(chats, tickets, 'all', 'all', '0170 1234')).toEqual(['c-a', 'c-b', 'c-c'])
  })

  it('keeps ticket keys apart per table', () => {
    expect(ticketKey({ source: 'product_wishes', id: '1' })).not.toBe(ticketKey({ source: 'machine_feedback', id: '1' }))
  })

  it('makes initials and a stable colour', () => {
    expect(initials({ custom_name: null, profile_name: 'Anna Maria Weber', username: null, wa_id: null })).toBe('AW')
    expect(initials({ custom_name: null, profile_name: null, username: 'erika', wa_id: null })).toBe('E')
    expect(initials({ custom_name: null, profile_name: null, username: null, wa_id: '491701' })).toBe('+49')
    expect(initials({ custom_name: '🙂 Özlem', profile_name: null, username: null, wa_id: null })).toBe('Ö')
    expect(avatarClass('x')).toBe(avatarClass('x'))
  })
})
