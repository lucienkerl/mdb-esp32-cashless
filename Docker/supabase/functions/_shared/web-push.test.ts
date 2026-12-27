import { assert, assertEquals } from 'jsr:@std/assert'
import { androidChannelId, buildFcmMessage, isFcmTokenGone } from './web-push.ts'

Deno.test('FCM message for Android', () => {
  const m = buildFcmMessage('tok', 'android', {
    title: 'Erika', subtitle: 'S', body: 'Hallo', tag: 'm1', group: 'c1',
    data: { type: 'whatsapp', conversation_id: 'c1', n: 5 as unknown as string },
  })
  assertEquals(m, {
    token: 'tok',
    notification: { title: 'Erika', body: 'S\nHallo' },
    data: { type: 'whatsapp', conversation_id: 'c1', n: '5' },
    android: { priority: 'high', notification: { channel_id: 'messages', tag: 'm1' } },
  })
})

Deno.test('Android channels', () => {
  assertEquals(['sale', 'low_stock', 'machine_offline', 'ota_failed', 'inbox', 'new_deals', undefined].map(androidChannelId),
    ['sales', 'stock', 'machines', 'machines', 'messages', 'deals', 'sales'])
})

Deno.test('only token errors remove a device', () => {
  assert(isFcmTokenGone(404, { error: { details: [{ errorCode: 'UNREGISTERED' }] } }))
  assert(isFcmTokenGone(400, { error: { details: [{ errorCode: 'INVALID_ARGUMENT' }, { fieldViolations: [{ field: 'message.token' }] }] } }))
  assert(!isFcmTokenGone(400, { error: { details: [{ errorCode: 'INVALID_ARGUMENT' }, { fieldViolations: [{ field: 'message.android' }] }] } }))
  assert(!isFcmTokenGone(404, null))
  assert(!isFcmTokenGone(503, { error: { details: [] } }))
})
