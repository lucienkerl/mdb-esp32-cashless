import { describe, it, expect, vi, beforeEach } from 'vitest'
import { flushPromises, mount } from '@vue/test-utils'
import { computed, reactive, ref, watch } from 'vue'
import de from '@/../i18n/locales/de.json'

const lookup = (key: string) => key.split('.').reduce((n: any, k) => n?.[k], de)
const t = (key: string, p?: Record<string, unknown>) => {
  const s = lookup(key)
  return typeof s === 'string' ? s.replace(/\{(\w+)\}/g, (_: string, k: string) => String(p?.[k] ?? `{${k}}`)) : key
}
Object.entries({ ref, computed, watch, reactive }).forEach(([k, v]) => vi.stubGlobal(k, v))
vi.stubGlobal('useI18n', () => ({ t, te: (k: string) => typeof lookup(k) === 'string' }))
vi.stubGlobal('useOrganization', () => ({ organization: ref({ id: 'co' }), role: ref('admin') }))
vi.stubGlobal('useWhatsAppInbox', () => ({ refresh: () => {} }))
let calls: any[] = []
let answer: (o: any) => any
vi.stubGlobal('useSupabaseClient', () => ({
  functions: { invoke: (_: string, o: any) => { calls.push(o.body ?? o.method); return Promise.resolve(answer(o)) } },
  rpc: () => Promise.resolve({ data: [{ sent: 900 }], error: null }),
}))
// `import.meta.client` is Nuxt's; the test build knows nothing about it.
;(import.meta as any).client = true
const Card = (await import('../settings/WhatsAppCard.vue')).default

const channel = {
  id: 'ch', phone_number_id: '111', waba_id: '9', display_phone_number: '+49 170 1', verified_name: 'Demo', enabled: true, retention_days: 365,
  send_read_receipts: false, push_preview: true, auto_assign_machine: true, last_webhook_at: null, has_credentials: true,
  token_expires_at: new Date(Date.now() + 5 * 86_400_000 - 1000).toISOString(), webhook_url: 'https://a.de/x', verify_token: 'v',
}
const ok = (data: any) => ({ data, error: null })
const refuse = (status: number, body: any) => ({ data: null, error: { name: 'FunctionsHttpError', context: new Response(JSON.stringify(body), { status }) } })
async function open(first: any) {
  answer = () => first
  const w = mount(Card)
  // The card loads through a watcher that only runs in the browser build.
  await (w.vm as any).load?.()
  await flushPromises()
  return w
}
beforeEach(() => { calls = [] })

describe('WhatsApp settings', () => {
  it('is not there when the server has WhatsApp switched off or does not know it', async () => {
    expect((await open(ok({ available: false, channel: null }))).text()).toBe('')
    expect((await open(refuse(404, {}))).text()).toBe('')
  })

  it('shows the stored switches, warns before the token expires, never shows secrets', async () => {
    const w = await open(ok({ available: true, channel }))
    const state = (label: string) => w.find(`[role=switch][aria-label="${label}"]`).attributes('aria-checked')
    expect([state('WhatsApp eingeschaltet'), state('Lesebestätigungen senden'), state('Automat erkennen')]).toEqual(['true', 'false', 'true'])
    expect(w.text()).toContain('läuft in 5 Tag(en) ab')
    expect(w.text()).toContain('900 Nachrichten')
    answer = () => ok({ channel: { ...channel, send_read_receipts: true } })
    await w.find('[role=switch][aria-label="Lesebestätigungen senden"]').trigger('click')
    await flushPromises()
    expect(calls.at(-1)).toEqual({ action: 'save', send_read_receipts: true })
    expect(state('Lesebestätigungen senden')).toBe('true')
  })

  it('sends only what was entered and explains a refusal', async () => {
    const w = await open(ok({ available: true, channel }))
    await w.findAll('button').find(b => b.text() === 'Zugangsdaten ändern')!.trigger('click')
    answer = () => refuse(422, { error: 'meta_rejected', message: 'Invalid OAuth access token' })
    await w.find('[name=wa-access-token]').setValue(' neu ')
    await w.find('form').trigger('submit')
    await flushPromises()
    expect(calls.at(-1)).toMatchObject({ action: 'save', access_token: 'neu' })
    expect(calls.at(-1)).not.toHaveProperty('app_secret')
    expect(w.text()).toContain('Meta hat diese Angaben nicht angenommen.')
    expect(w.text()).toContain('Invalid OAuth access token')
  })
})
