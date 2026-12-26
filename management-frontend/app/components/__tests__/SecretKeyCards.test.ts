import { describe, it, expect, vi, beforeEach } from 'vitest'
import { flushPromises, mount } from '@vue/test-utils'
import { computed, ref, watch } from 'vue'

Object.entries({ ref, computed, watch }).forEach(([k, v]) => vi.stubGlobal(k, v))
vi.stubGlobal('useI18n', () => ({ t: (k: string) => k }))
vi.stubGlobal('useOrganization', () => ({ organization: ref({ id: 'co' }), role: ref('admin') }))
vi.stubGlobal('useRuntimeConfig', () => ({ public: { supabase: { url: 'https://api.test' } } }))

let status: any
let updates: any[] = []
let asked: string[] = []
let fullKey: any
const select = vi.fn()
vi.stubGlobal('useSupabaseClient', () => ({
  rpc: (name: string, args?: any) => {
    if (name === 'get_company_key_status') return Promise.resolve(status)
    asked.push(args.p_name)
    return Promise.resolve(fullKey)
  },
  from: () => ({ select, update: (row: any) => { updates.push(row); return { eq: () => Promise.resolve({ error: null }) } } }),
}))
const Ai = (await import('../settings/AiKeyCard.vue')).default
const Stripe = (await import('../settings/StripeCard.vue')).default

async function open(card: any, load: string) {
  const w = mount(card)
  // The cards load through a watcher that only runs in the browser build.
  await (w.vm as any)[load]()
  await flushPromises()
  return w
}
beforeEach(() => { updates = []; asked = []; select.mockClear() })

describe('key cards in Settings', () => {
  it('show the masked hints and never select the keys themselves', async () => {
    status = { data: { anthropic_api_key: 'sk-ant-api...3333', stripe_secret_key: 'sk_test_AA...1111', stripe_publishable_key: 'pk_test_BB...2222', stripe_webhook_secret: null }, error: null }
    expect((await open(Ai, 'loadAiKey')).text()).toContain('sk-ant-api...3333')
    const stripe = (await open(Stripe, 'loadStripeKeys')).text()
    expect(stripe).toContain('sk_test_AA...1111')
    expect(stripe).not.toContain('Webhook:')
    expect(select).not.toHaveBeenCalled()
  })

  it('show no active key when none is stored', async () => {
    status = { data: { anthropic_api_key: null, stripe_secret_key: null, stripe_publishable_key: null, stripe_webhook_secret: null }, error: null }
    expect((await open(Ai, 'loadAiKey')).text()).not.toContain('settings.aiKeyActive')
    expect((await open(Stripe, 'loadStripeKeys')).text()).not.toContain('settings.stripeActive')
  })

  it('say so when the status cannot be loaded, instead of looking empty', async () => {
    status = { data: null, error: { message: 'not authorized' } }
    expect((await open(Ai, 'loadAiKey')).text()).toContain('not authorized')
    expect((await open(Stripe, 'loadStripeKeys')).text()).toContain('not authorized')
  })

  it('show the full key only after a click, and hide it again', async () => {
    status = { data: { stripe_secret_key: 'sk_test_AA...1111', stripe_publishable_key: 'pk_test_BB...2222', stripe_webhook_secret: 'whsec_CCCC...3333' }, error: null }
    fullKey = { data: 'sk_test_full', error: null }
    const w = await open(Stripe, 'loadStripeKeys')
    expect(asked).toEqual([])
    await w.findAll('button[title="settings.showKey"]')[0]!.trigger('click')
    await flushPromises()
    expect(asked).toEqual(['stripe_secret_key'])
    expect(w.text()).toContain('sk_test_full')
    await w.find('button[title="settings.hideKey"]').trigger('click')
    expect(w.text()).not.toContain('sk_test_full')
    expect(w.text()).toContain('sk_test_AA...1111')
  })

  it('say so when the full key is refused', async () => {
    status = { data: { anthropic_api_key: 'sk-ant-api...3333' }, error: null }
    fullKey = { data: null, error: { message: 'not authorized' } }
    const w = await open(Ai, 'loadAiKey')
    await w.find('button[title="settings.showKey"]').trigger('click')
    await flushPromises()
    expect(w.text()).toContain('not authorized')
  })

  it('save a new key and show its hint', async () => {
    status = { data: { anthropic_api_key: 'sk-ant-api...4444' }, error: null }
    const w = mount(Ai)
    await w.find('#ai-api-key').setValue(' sk-ant-new ')
    await w.find('form').trigger('submit')
    await flushPromises()
    expect(updates).toEqual([{ anthropic_api_key: 'sk-ant-new' }])
    expect(w.text()).toContain('sk-ant-api...4444')
  })
})
