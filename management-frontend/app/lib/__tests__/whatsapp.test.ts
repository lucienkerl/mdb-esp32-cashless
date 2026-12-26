import { describe, expect, it } from 'vitest'
import {
  firstName,
  listTime,
  formatPhone,
  templateCostTier, templatePreview,
  activeColleagues, presenceLabel, type Presence, infoReaders, infoTimeline, lastArrivedId, type MessageInfo,
  canRetry, conversationName, deliveryState, filterConversations, formatBytes, formatDuration, lastInboundId,
  linkParts, mediaKind, mergeMessages, messageContacts, messageLocation, playablePath, unreadChats, uploadPath,
  windowLeftMs, windowNotice, type WhatsAppConversation, type WhatsAppMessage,
} from '../whatsapp'

const H = 3_600_000
const NOW = Date.parse('2026-12-26T12:00:00Z')
const ago = (ms: number) => new Date(NOW - ms).toISOString()

const conv = (o: Partial<WhatsAppConversation>): WhatsAppConversation => ({
  id: 'a', channel_id: 'ch', wa_user_id: null, wa_id: null, username: null, profile_name: null, custom_name: null,
  machine_id: null, status: 'open', unread_count: 0, last_message_at: null, last_message_preview: null,
  last_message_type: null, last_message_direction: null, last_inbound_at: null, ...o,
})
const msg = (o: Partial<WhatsAppMessage>): WhatsAppMessage => ({
  id: 'm', conversation_id: 'a', wamid: null, client_id: null, direction: 'in', type: 'text', body: null,
  reply_to_wamid: null, reaction_in: null, reaction_out: null, media_path: null, playback_path: null, thumb_path: null,
  mime_type: null, file_name: null, file_size: null, duration_ms: null, media_status: null, status: null,
  error_code: null, error_text: null, sent_by: null, wa_timestamp: ago(0), created_at: ago(0), payload: null, ...o,
})

describe('24 h window', () => {
  it('counts from the last customer message', () => {
    expect(windowLeftMs(ago(1 * H), NOW)).toBe(23 * H)
    expect(windowLeftMs(ago(24 * H), NOW)).toBe(0)
    expect(windowLeftMs(null, NOW)).toBe(0)
    expect(windowLeftMs('nonsense', NOW)).toBe(0)
    expect(windowLeftMs(ago(-5 * H), NOW)).toBe(24 * H)
  })
  it('is mentioned only when it matters', () => {
    expect([windowNotice(23 * H), windowNotice(4 * H), windowNotice(4 * H - 1), windowNotice(0)])
      .toEqual(['none', 'none', 'closing', 'closed'])
  })
})

describe('conversations', () => {
  it('names a customer by the best known name', () => {
    expect(conversationName(conv({ custom_name: 'Chef', profile_name: 'P', wa_id: '49' }))).toBe('Chef')
    expect(conversationName(conv({ profile_name: 'P', username: 'u' }))).toBe('P')
    expect(conversationName(conv({ username: 'u', wa_id: '49' }))).toBe('@u')
    expect(conversationName(conv({ wa_id: '49170' }))).toBe('+49170')
    expect(conversationName(conv({}))).toBe('WhatsApp')
  })
  const list = [
    conv({ id: 'old', profile_name: 'Erika', last_message_at: ago(5 * H) }),
    conv({ id: 'new', wa_id: '491701234567', last_message_at: ago(1 * H), unread_count: 2 }),
    conv({ id: 'done', status: 'done', last_message_at: ago(2 * H), last_message_preview: 'Danke' }),
    conv({ id: 'done-unread', status: 'done', unread_count: 1, last_message_at: ago(3 * H) }),
  ]
  const ids = (...a: Parameters<typeof filterConversations>) => filterConversations(...a).map(c => c.id)
  it('filters and sorts', () => {
    expect(ids(list, 'open')).toEqual(['new', 'done-unread', 'old'])
    expect(ids(list, 'unread')).toEqual(['new', 'done-unread'])
    expect(ids(list, 'done')).toEqual(['done', 'done-unread'])
    expect(ids(list, 'all')).toHaveLength(4)
    expect(unreadChats(list)).toBe(2)
  })
  it('searches name, preview and number as typed', () => {
    expect(ids(list, 'all', ' erika ')).toEqual(['old'])
    expect(ids(list, 'all', 'dank')).toEqual(['done'])
    expect(ids(list, 'all', '0170 123')).toEqual(['new'])
    expect(ids(list, 'all', '+49 170')).toEqual(['new'])
    expect(ids(list, 'all', '000')).toEqual(['new']) // only zeros: any number matches
    expect(ids(list, 'all', 'xyz')).toEqual([])
  })
})

describe('messages', () => {
  it('merges by id and client_id, ordered by time', () => {
    const local = msg({ id: 'tmp', client_id: 'c1', direction: 'out', status: 'sending', wa_timestamp: ago(10) })
    const server = msg({ id: 's1', client_id: 'c1', direction: 'out', status: 'sent', wa_timestamp: ago(5) })
    const older = msg({ id: 'o', wa_timestamp: ago(1000) })
    const merged = mergeMessages([local], [server, older])
    expect(merged.map(m => m.id)).toEqual(['o', 's1'])
    expect(mergeMessages(merged, [{ ...server, status: 'read' }]).map(m => m.status)).toEqual([null, 'read'])
    expect(mergeMessages(merged, [])).toEqual(merged)
  })
  it('keeps a long text when a realtime update leaves it out', () => {
    const { body: _, ...update } = msg({ id: 'x', status: 'read' })
    expect(mergeMessages([msg({ id: 'x', body: 'lang', status: 'sent' })], [update as WhatsAppMessage])[0]).toMatchObject({ body: 'lang', status: 'read' })
  })
  it('keeps the order stable for equal times', () => {
    expect(mergeMessages([], [msg({ id: 'b' }), msg({ id: 'a' })]).map(m => m.id)).toEqual(['a', 'b'])
  })
  it('maps the status', () => {
    expect([null, 'sending', 'sent', 'delivered', 'read', 'played', 'failed', 'unknown'].map(s => deliveryState(s as any)))
      .toEqual(['none', 'waiting', 'sent', 'delivered', 'read', 'read', 'failed', 'unknown'])
  })
  it('offers a retry only while it can work', () => {
    expect(canRetry(msg({ direction: 'out', status: 'failed' }), true)).toBe(true)
    expect(canRetry(msg({ direction: 'out', status: 'unknown' }), true)).toBe(true)
    expect(canRetry(msg({ direction: 'out', status: 'failed' }), false)).toBe(false)
    expect(canRetry(msg({ direction: 'out', status: 'sent' }), true)).toBe(false)
  })
  it('finds the newest received message by arrival', () => {
    expect(lastInboundId([])).toBeNull()
    expect(lastInboundId([
      msg({ id: 'x', created_at: ago(1), wa_timestamp: ago(500) }),
      msg({ id: 'y', created_at: ago(9) }),
      msg({ id: 'z', direction: 'out', status: 'sent' }),
    ])).toBe('x')
  })
  it('prefers the converted file', () => {
    expect(playablePath(msg({ media_path: 'a', playback_path: 'b' }))).toBe('b')
    expect(playablePath(msg({ media_path: 'a' }))).toBe('a')
  })
})

describe('attachments', () => {
  it('chooses the WhatsApp type', () => {
    expect(['image/jpeg', 'image/heic', 'image/gif', 'image/svg+xml', 'video/mp4', 'audio/mpeg', 'application/pdf', ''].map(mediaKind))
      .toEqual(['image', 'image', 'document', 'document', 'video', 'document', 'document', 'document'])
  })
  it('builds a safe path', () => {
    expect(uploadPath('co', 'cl', 'Rechnung März.PDF')).toBe('co/outgoing/cl/file.pdf')
    expect(uploadPath('co', 'cl', '../../x')).toBe('co/outgoing/cl/file')
  })
})

describe('display', () => {
  it('durations and sizes', () => {
    expect([formatDuration(75_000), formatDuration(null), formatDuration(3_600_000)]).toEqual(['1:15', '0:00', '60:00'])
    expect([formatBytes(500), formatBytes(1536), formatBytes(1536, ','), formatBytes(2_097_152), formatBytes(20_971_520), formatBytes(null)])
      .toEqual(['500 B', '1.5 KB', '1,5 KB', '2 MB', '20 MB', ''])
  })
  it('locations and contacts from untrusted payloads', () => {
    expect(messageLocation({ latitude: 48.1, longitude: 11.5, name: 'X' })).toEqual({ latitude: 48.1, longitude: 11.5, name: 'X', address: null })
    expect(messageLocation({ latitude: '48', longitude: 11 })).toBeNull()
    expect(messageLocation({ latitude: 99, longitude: 11 })).toBeNull()
    expect(messageLocation(null)).toBeNull()
    expect(messageContacts({ contacts: [{ name: { formatted_name: 'Max' }, phones: [{ phone: '+49' }, {}] }, null, {}] }))
      .toEqual([{ name: 'Max', phones: ['+49'] }])
    expect(messageContacts({ contacts: 'x' })).toEqual([])
  })
  it('finds links without swallowing punctuation', () => {
    expect(linkParts('Siehe https://a.de/x?y=1. Ok')).toEqual([
      { text: 'Siehe ', href: null }, { text: 'https://a.de/x?y=1', href: 'https://a.de/x?y=1' }, { text: '. Ok', href: null },
    ])
    expect(linkParts('javascript:alert(1)')).toEqual([{ text: 'javascript:alert(1)', href: null }])
    expect(linkParts('')).toEqual([])
  })
})

describe('who else is here', () => {
  const p = (user_id: string, state: Presence['state'], at: number, conversation_id = 'c'): Presence =>
    ({ conversation_id, user_id, name: user_id, state, at })
  const now = 1_000_000

  it('lists active colleagues of this chat, typing first', () => {
    const list = [p('anna', 'viewing', now), p('ben', 'typing', now), p('me', 'typing', now), p('cem', 'left', now), p('dora', 'viewing', now, 'other')]
    expect(activeColleagues(list, 'c', 'me', now).map(x => x.user_id)).toEqual(['ben', 'anna'])
  })

  it('typing fades to viewing after 12 s, viewing ends after 45 s', () => {
    const at = (age: number, state: Presence['state'] = 'typing') => activeColleagues([p('ben', state, now - age)], 'c', 'me', now)[0]?.state
    expect([at(0), at(11_999), at(12_000), at(44_999), at(45_000)]).toEqual(['typing', 'typing', 'viewing', 'viewing', undefined])
  })

  it('names those who type, else those who look', () => {
    expect(presenceLabel([p('ben', 'typing', now), p('cem', 'typing', now), p('anna', 'viewing', now)])).toEqual({ state: 'typing', names: 'ben, cem' })
    expect(presenceLabel([p('anna', 'viewing', now)])).toEqual({ state: 'viewing', names: 'anna' })
    expect(presenceLabel([])).toBeNull()
  })
})

describe('message info', () => {
  const base: MessageInfo = {
    id: 'm', direction: 'out', type: 'text', wa_timestamp: '2026-12-26T10:00:00Z', created_at: '2026-12-26T10:00:00Z',
    status: 'read', status_times: { read: '2026-12-26T10:05:00Z', sent: '2026-12-26T10:00:01Z', delivered: '2026-12-26T10:00:03Z' },
    error_text: null, sent_by: 'anna', team_read_at: null,
    members: [
      { user_id: 'carl', name: 'Carl', read_at: null },
      { user_id: 'ben', name: 'Ben', read_at: '2026-12-26T10:07:00Z' },
      { user_id: 'anna', name: 'Anna', read_at: '2026-12-26T10:00:00Z' },
      { user_id: 'me', name: 'Zoe', read_at: null },
    ],
  }

  it('lists the outgoing times in order, without statuses that never came', () => {
    expect(infoTimeline(base).map(r => r.event)).toEqual(['written', 'sent', 'delivered', 'read'])
  })

  it('lists customer and arrival time for incoming messages', () => {
    const rows = infoTimeline({ ...base, direction: 'in', status: null, status_times: {}, wa_timestamp: '2026-12-26T09:59:00Z' })
    expect(rows.map(r => r.event)).toEqual(['customerSent', 'received'])
  })

  it('splits readers (earliest first) from those who have not read yet (me first)', () => {
    const { read, notYet } = infoReaders(base, 'me')
    expect(read.map(m => m.name)).toEqual(['Anna', 'Ben'])
    expect(notYet.map(m => m.name)).toEqual(['Zoe', 'Carl'])
  })

  it('finds the message that arrived last in either direction', () => {
    const msgs = [
      { id: 'a', direction: 'in', created_at: '2026-12-26T10:00:00Z' },
      { id: 'b', direction: 'out', created_at: '2026-12-26T10:02:00Z' },
      { id: 'c', direction: 'in', created_at: '2026-12-26T10:01:00Z' },
    ] as WhatsAppMessage[]
    expect(lastArrivedId(msgs)).toBe('b')
    expect(lastArrivedId([])).toBeNull()
  })
})

describe('templates', () => {
  const tpl = {
    name: 'x', language: 'de', category: 'marketing', params: ['1', 'ort'], named: false,
    header: 'Hallo', body: 'Hi {{1}}, am {{ ort }}.', footer: 'VMflow', buttons: [], supported: true,
  }
  it('fills in the preview and keeps empty placeholders visible', () => {
    expect(templatePreview(tpl, ['Erika', ''])).toBe('Hallo\n\nHi Erika, am {{ ort }}.\n\nVMflow')
  })
  it('maps the category to the price tier', () => {
    expect([templateCostTier('marketing'), templateCostTier('utility'), templateCostTier('authentication'), templateCostTier('?')])
      .toEqual(['marketing', 'utility', 'authentication', 'utility'])
  })
  it('lets a failed template be retried outside the window, text not', () => {
    const failed = { direction: 'out' as const, status: 'failed' as const, error_code: null }
    expect(canRetry({ ...failed, type: 'template' }, false)).toBe(true)
    expect(canRetry({ ...failed, type: 'text' }, false)).toBe(false)
  })
})

describe('phone numbers and first names', () => {
  it('groups numbers like the apps', () => {
    expect(formatPhone('491700000004')).toBe('+49 170 0000004')
    expect(formatPhone('14155550100')).toBe('+1 415 5550100')
    expect(formatPhone('49170')).toBe('+49170')
  })
  it('takes a first name only from a real name', () => {
    expect(firstName('Erika Beispiel')).toBe('Erika')
    expect(firstName('+49 170 0000004')).toBeNull()
    expect(firstName('@snackfan')).toBeNull()
    expect(firstName(null)).toBeNull()
  })
})

describe('list time', () => {
  const now = new Date(2026, 11, 26, 15, 0).getTime()
  it('is the time today, "yesterday", then the date', () => {
    expect(listTime(new Date(2026, 11, 26, 9, 5).toISOString(), 'de', 'Gestern', now)).toBe('09:05')
    expect(listTime(new Date(2026, 11, 25, 23, 0).toISOString(), 'de', 'Gestern', now)).toBe('Gestern')
    expect(listTime(new Date(2026, 11, 20, 8, 0).toISOString(), 'de', 'Gestern', now)).toBe('20.12.2026')
  })
})
