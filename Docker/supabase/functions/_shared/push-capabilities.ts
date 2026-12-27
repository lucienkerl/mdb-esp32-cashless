/**
 * Which push a device can take, by what its app said it understands.
 *
 * The apps send `capabilities` with every `register-push` (stored in
 * `push_subscriptions.capabilities`). A device that never sent any runs an
 * app from before this existed: it keeps getting every type it got back
 * then (LEGACY_PUSH_TYPES), but nothing newer. A new type therefore goes
 * only to devices whose app lists it, e.g. `whatsapp`.
 *
 * Web subscriptions always count as capable: the web app is served by this
 * same server, so it is always the version that sends the push.
 *
 * Adding a push type: leave LEGACY_PUSH_TYPES alone, add the type to
 * PUSH_CAPABILITIES in the web app, iOS and Android once they handle it.
 */

/** Every type the apps handled before they reported capabilities. Never grows. */
export const LEGACY_PUSH_TYPES: ReadonlySet<string> = new Set([
  'sale',
  'low_stock',
  'machine_offline',
  'machine_online',
  'inbox',
  'new_deals',
])

export interface CapabilitySubscription {
  platform: 'web' | 'android' | 'ios'
  capabilities?: string[] | null
}

/** Cleans what a client sent: short lowercase names, at most 32. Anything else = nothing reported. */
export function parseCapabilities(raw: unknown): string[] | null {
  if (!Array.isArray(raw)) return null
  const names = raw
    .filter((c): c is string => typeof c === 'string')
    .map((c) => c.trim().toLowerCase())
    .filter((c) => /^[a-z0-9_]{1,40}$/.test(c))
  return [...new Set(names)].slice(0, 32)
}

export function hasCapability(sub: CapabilitySubscription, capability: string): boolean {
  if (sub.platform === 'web') return true
  return (sub.capabilities ?? []).includes(capability)
}

/** May this device be sent a push of `notificationType`? */
export function subscriptionAccepts(sub: CapabilitySubscription, notificationType: string): boolean {
  return LEGACY_PUSH_TYPES.has(notificationType) || hasCapability(sub, notificationType)
}

/**
 * The icon badge for this device. An app without the WhatsApp inbox can
 * neither show nor clear unread chats, so it gets the count without them.
 */
export function badgeFor(
  payload: { badge?: number; badgeWithoutWhatsapp?: number },
  sub: CapabilitySubscription,
): number | undefined {
  if (typeof payload.badgeWithoutWhatsapp === 'number' && !hasCapability(sub, 'whatsapp')) {
    return payload.badgeWithoutWhatsapp
  }
  return payload.badge
}
