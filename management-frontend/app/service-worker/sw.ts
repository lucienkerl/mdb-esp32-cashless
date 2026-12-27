/// <reference lib="webworker" />
import { precacheAndRoute } from 'workbox-precaching'

declare let self: ServiceWorkerGlobalScope

// ─── Precache manifest (required by vite-plugin-pwa injectManifest build) ───
// globPatterns is [] so this receives an empty array — nothing to cache.
// The SW exists solely for push notification handling.
precacheAndRoute(self.__WB_MANIFEST)

// ─── Lifecycle: activate immediately ────────────────────────────────────────
self.addEventListener('install', () => self.skipWaiting())
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()))

// ─── SKIP_WAITING message handler (for app update flow) ─────────────────────
self.addEventListener('message', (event) => {
  if (event.data?.type === 'SKIP_WAITING') {
    self.skipWaiting()
  }
})

// ─── Push notification handler ──────────────────────────────────────────────
self.addEventListener('push', (event) => {
  if (!event.data) return

  let payload: { title?: string; body?: string; icon?: string; image?: string; data?: Record<string, unknown> }
  try {
    payload = event.data.json()
  } catch {
    payload = { title: 'VMflow', body: event.data.text() }
  }

  const title = payload.title ?? 'VMflow'
  const options: NotificationOptions = {
    body: payload.body ?? '',
    icon: payload.image ?? payload.icon,
    badge: undefined,
    image: payload.image,
    data: payload.data ?? {},
    // One notification per type and machine: a second machine going offline
    // must not replace the first one's alert.
    tag: payload.data?.type
      ? String(payload.data.type) + (payload.data.machine_id ? `:${payload.data.machine_id}` : '')
      : undefined,
  }

  event.waitUntil(self.registration.showNotification(title, options))
})

// ─── Notification click handler ─────────────────────────────────────────────
self.addEventListener('notificationclick', (event) => {
  event.notification.close()

  const data = event.notification.data as Record<string, unknown> | undefined

  let targetUrl = '/'
  if (data?.type === 'sale' && data?.embedded_id) {
    targetUrl = `/machines`
  } else if (
    (data?.type === 'low_stock' || data?.type === 'machine_offline' || data?.type === 'machine_online') &&
    data?.machine_id
  ) {
    targetUrl = `/machines/${data.machine_id}`
  } else if (data?.type === 'machine_offline' || data?.type === 'machine_online') {
    targetUrl = '/devices'
  } else if (data?.type === 'ota_failed') {
    targetUrl = '/firmware'
  }

  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clientList) => {
      for (const client of clientList) {
        if (new URL(client.url).origin === self.location.origin && 'focus' in client) {
          client.focus()
          client.navigate(targetUrl)
          return
        }
      }
      return self.clients.openWindow(targetUrl)
    }),
  )
})
