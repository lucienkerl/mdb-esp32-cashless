import { assert, assertEquals } from 'jsr:@std/assert'
import { badgeFor, LEGACY_PUSH_TYPES, parseCapabilities, subscriptionAccepts } from './push-capabilities.ts'

const oldIos = { platform: 'ios' as const, capabilities: null }
const newIos = { platform: 'ios' as const, capabilities: ['whatsapp'] }
const newAndroidNothing = { platform: 'android' as const, capabilities: [] }
const web = { platform: 'web' as const, capabilities: null }

Deno.test('an old app keeps every type it got before, but nothing newer', () => {
  for (const type of LEGACY_PUSH_TYPES) assert(subscriptionAccepts(oldIos, type), type)
  assert(!subscriptionAccepts(oldIos, 'whatsapp'))
  assert(!subscriptionAccepts({ platform: 'android' }, 'whatsapp'))
})

Deno.test('a new type only goes to apps that report it', () => {
  assert(subscriptionAccepts(newIos, 'whatsapp'))
  assert(!subscriptionAccepts(newAndroidNothing, 'whatsapp'))
  assert(subscriptionAccepts(newAndroidNothing, 'sale'))
  assert(!subscriptionAccepts(newIos, 'something_later'))
})

Deno.test('the web app always matches the server', () => {
  assert(subscriptionAccepts(web, 'whatsapp'))
  assert(subscriptionAccepts(web, 'something_later'))
})

Deno.test('an app without the WhatsApp inbox gets the badge without chats', () => {
  const p = { badge: 5, badgeWithoutWhatsapp: 2 }
  assertEquals(badgeFor(p, oldIos), 2)
  assertEquals(badgeFor(p, newIos), 5)
  assertEquals(badgeFor({ badge: 5 }, oldIos), 5)
  assertEquals(badgeFor({}, oldIos), undefined)
})

Deno.test('capabilities from the client are cleaned', () => {
  assertEquals(parseCapabilities(undefined), null)
  assertEquals(parseCapabilities('whatsapp'), null)
  assertEquals(parseCapabilities(['WhatsApp ', 'whatsapp', 3, '', 'x y', 'a'.repeat(41)]), ['whatsapp'])
  assertEquals(parseCapabilities([]), [])
  assertEquals(parseCapabilities(Array.from({ length: 40 }, (_, i) => `c${i}`))!.length, 32)
})
