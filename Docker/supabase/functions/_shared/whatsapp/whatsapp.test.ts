import { assert, assertEquals } from 'jsr:@std/assert'
import { parseWebhook, type MessageEvent } from './parse.ts'
import { hmacSha256Hex, safeEqual, verifySignature } from './signature.ts'
import { accountHasNumber, fetchPhoneNumber, graphRequest, isMetaMediaUrl, mediaMessage, reactionMessage, sentMessageId, textMessage } from './client.ts'
import { pushBody } from './push.ts'

const wrap = (value: Record<string, unknown>, field = 'messages') => ({
  object: 'whatsapp_business_account',
  entry: [{ id: '1', changes: [{ field, value: { metadata: { phone_number_id: '111' }, ...value } }] }],
})
const contact = { profile: { name: 'Erika' }, wa_id: '491701', user_id: 'DE.1' }
const base = { from: '491701', from_user_id: 'DE.1', id: 'wamid.A', timestamp: '1766700000' }
const one = (m: Record<string, unknown>) =>
  parseWebhook(wrap({ contacts: [contact], messages: [{ ...base, ...m }] }))[0] as MessageEvent

Deno.test('text message', () => {
  const e = one({ type: 'text', text: { body: 'Hallo' } })
  assertEquals([e.kind, e.type, e.body, e.userId, e.waId, e.profileName, e.phoneNumberId],
    ['message', 'text', 'Hallo', 'DE.1', '491701', 'Erika', '111'])
  assertEquals(e.timestamp, new Date(1766700000000).toISOString())
})

Deno.test('customer without a visible phone number', () => {
  const [e] = parseWebhook(wrap({
    contacts: [{ profile: { name: 'E', username: 'erika' }, user_id: 'DE.1' }],
    messages: [{ from_user_id: 'DE.1', id: 'x', timestamp: '1', type: 'text', text: { body: 'a' } }],
  })) as MessageEvent[]
  assertEquals([e.waId, e.userId, e.username], [null, 'DE.1', 'erika'])
})

Deno.test('voice note and audio file are told apart', () => {
  assertEquals(one({ type: 'audio', audio: { id: 'm', mime_type: 'audio/ogg; codecs=opus', voice: true } }).type, 'voice')
  assertEquals(one({ type: 'audio', audio: { id: 'm', voice: false } }).type, 'audio')
})

Deno.test('media, caption, file name, quote', () => {
  const e = one({ type: 'document', document: { id: 'm1', caption: 'c', filename: 'a.pdf', mime_type: 'application/pdf' }, context: { id: 'wamid.Q' } })
  assertEquals([e.mediaId, e.body, e.fileName, e.mimeType, e.replyTo], ['m1', 'c', 'a.pdf', 'application/pdf', 'wamid.Q'])
})

Deno.test('location, contacts, button', () => {
  assertEquals(one({ type: 'location', location: { latitude: 1, longitude: 2, name: 'Hier' } }).payload, { latitude: 1, longitude: 2, name: 'Hier' })
  assertEquals(one({ type: 'contacts', contacts: [{ name: { formatted_name: 'Max' } }] }).body, 'Max')
  assertEquals(one({ type: 'button', button: { text: 'Ja' } }).body, 'Ja')
})

Deno.test('unknown types are kept as unsupported', () => {
  const e = one({ type: 'hologram', hologram: {} })
  assertEquals([e.type, e.payload?.type], ['unsupported', 'hologram'])
  assertEquals(one({ type: 'image', image: {} }).type, 'unsupported')
})

Deno.test('NUL characters are removed, also inside payloads', () => {
  assertEquals(one({ type: 'text', text: { body: 'a\u0000b' } }).body, 'ab')
  assertEquals(one({ type: 'location', location: { name: 'x\u0000', deep: { y: '\u0000z' } } }).payload, { name: 'x', deep: { y: 'z' } })
})

Deno.test('reaction set and removed', () => {
  const r = (reaction: unknown) => parseWebhook(wrap({ messages: [{ ...base, type: 'reaction', reaction }] }))[0]
  assertEquals(r({ message_id: 'o', emoji: '👍' }), { kind: 'reaction', phoneNumberId: '111', targetWamid: 'o', emoji: '👍', timestamp: new Date(1766700000000).toISOString() })
  assertEquals((r({ message_id: 'o' }) as { emoji: unknown }).emoji, null)
})

Deno.test('statuses with and without errors', () => {
  const events = parseWebhook(wrap({ statuses: [
    { id: 'o', status: 'delivered' },
    { id: 'p', status: 'failed', errors: [{ code: 131047, title: 'T', error_data: { details: 'D' } }] },
  ] }))
  assertEquals(events[0], { kind: 'status', phoneNumberId: '111', wamid: 'o', status: 'delivered', errorCode: null, errorText: null })
  assertEquals(events[1], { kind: 'status', phoneNumberId: '111', wamid: 'p', status: 'failed', errorCode: 131047, errorText: 'D' })
})

Deno.test('changed user id', () => {
  const [e] = parseWebhook(wrap({ messages: [{ ...base, from_user_id: 'DE.2', type: 'system', system: { type: 'user_changed_user_id', previous_user_id: 'DE.1', wa_id: '4966' } }] }))
  assertEquals(e, { kind: 'user_change', phoneNumberId: '111', previousUserId: 'DE.1', previousWaId: '491701', newUserId: 'DE.2', newWaId: '4966' })
})

Deno.test('batches and garbage', () => {
  assertEquals(parseWebhook(wrap({ messages: [null, 5, { type: 'text' }, { ...base, type: 'text', text: { body: 'ok' } }] })).length, 1)
  for (const x of [null, 'x', [], {}, { object: 'page' }, wrap({ messages: 'x' }), wrap({ messages: [base] }, 'account_update')]) {
    assertEquals(parseWebhook(x), [])
  }
})

Deno.test('signature', async () => {
  // RFC 4231 test case 2
  assertEquals(await hmacSha256Hex('Jefe', 'what do ya want for nothing?'),
    '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843')
  const body = new TextEncoder().encode('{"a":"ü"}')
  const good = `sha256=${await hmacSha256Hex('s', body)}`
  assert(await verifySignature('s', body, good))
  assert(!await verifySignature('other', body, good))
  assert(!await verifySignature('s', new TextEncoder().encode('{"a":"u"}'), good))
  assert(!await verifySignature('s', body, null))
  assert(!await verifySignature('', body, `sha256=${'0'.repeat(64)}`))
  assert(safeEqual('abc', 'abc') && !safeEqual('abc', 'abcabc') && !safeEqual('abc', '') && !safeEqual('', 'a'))
})

Deno.test('request bodies', () => {
  assertEquals(textMessage({ waId: '49', userId: 'DE.1' }, 'hi', 'q'), {
    messaging_product: 'whatsapp', recipient_type: 'individual', to: '49',
    context: { message_id: 'q' }, type: 'text', text: { body: 'hi', preview_url: true },
  })
  const r = reactionMessage({ waId: null, userId: 'DE.1' }, 'o', '👍') as Record<string, unknown>
  assertEquals([r.recipient, 'to' in r], ['DE.1', false])
  assertEquals(sentMessageId({ messages: [{ id: 'w' }] }), 'w')
  assertEquals(sentMessageId({}), null)
})

Deno.test('the token only travels to Meta', () => {
  assert(isMetaMediaUrl('https://lookaside.fbsbx.com/whatsapp_business/attachments/?mid=1'))
  for (const u of ['http://lookaside.fbsbx.com/x', 'https://fbsbx.com.evil.de/', 'https://evilfbsbx.com/', 'https://kong:8000/', 'x', null]) {
    assert(!isMetaMediaUrl(u), String(u))
  }
})

Deno.test('media bodies', () => {
  const to = { waId: '49', userId: null }
  assertEquals(mediaMessage(to, { type: 'voice', id: 'm', caption: 'x' }).audio, { id: 'm', voice: true })
  assertEquals(mediaMessage(to, { type: 'voice', id: 'm' }).type, 'audio')
  assertEquals(mediaMessage(to, { type: 'document', id: 'm', caption: 'c', fileName: 'a.pdf' }, 'q').document, { id: 'm', caption: 'c', filename: 'a.pdf' })
  assertEquals(mediaMessage(to, { type: 'image', id: 'm', fileName: 'a.jpg' }).image, { id: 'm' })
})

Deno.test('Graph answers: ok, rejected, unclear', async () => {
  let mode = 'ok'
  let seen = { url: '', auth: null as string | null }
  const server = Deno.serve({ port: 0, onListen() {} }, async (req) => {
    seen = { url: req.url, auth: req.headers.get('authorization') }
    if (mode === 'slow') await new Promise((r) => setTimeout(r, 300))
    if (mode === 'rejected') return Response.json({ error: { code: 131047, message: 'm', error_data: { details: 'd' } } }, { status: 400 })
    if (mode === 'down') return new Response('oops', { status: 502 })
    if (mode === 'html') return new Response('<html>', { status: 200 })
    return Response.json({ id: '1', data: [{ id: '111' }] })
  })
  Deno.env.set('WHATSAPP_GRAPH_URL', `http://127.0.0.1:${server.addr.port}`)
  try {
    assertEquals((await fetchPhoneNumber({ phoneNumberId: '111', accessToken: 'tok' }, 'sec')).outcome, 'ok')
    assertEquals(seen.auth, 'Bearer tok')
    assert(seen.url.includes(`appsecret_proof=${await hmacSha256Hex('sec', 'tok')}`) && !seen.url.includes('tok&'))
    assertEquals((await accountHasNumber('t', '9', '111')).outcome, 'ok')
    assertEquals((await accountHasNumber('t', '9', '222')).outcome, 'rejected')
    mode = 'rejected'
    assertEquals(await graphRequest('t', 'POST', 'x', {}), { outcome: 'rejected', code: 131047, message: 'd' })
    mode = 'down'
    assertEquals((await graphRequest('t', 'POST', 'x', {})).outcome, 'unknown')
    mode = 'html'
    assertEquals((await graphRequest('t', 'POST', 'x', {})).outcome, 'unknown')
    mode = 'slow'
    assertEquals((await graphRequest('t', 'POST', 'x', {}, 50)).outcome, 'unknown')
  } finally {
    Deno.env.delete('WHATSAPP_GRAPH_URL')
    await new Promise((r) => setTimeout(r, 350))
    await server.shutdown()
  }
})

Deno.test('push wording', () => {
  assertEquals(pushBody({ type: 'voice', body: null, fileName: null }, 'de'), '🎤 Sprachnachricht')
  assertEquals(pushBody({ type: 'image', body: 'Schau', fileName: null }, 'fr'), '📷 Photo: Schau')
  assertEquals(pushBody({ type: 'document', body: null, fileName: 'a.pdf' }, 'en'), '📄 Document: a.pdf')
  assertEquals(pushBody({ type: 'text', body: '👍'.repeat(200), fileName: null }, 'nl'), '👍'.repeat(160) + '…')
})
