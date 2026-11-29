import { describe, it, expect, vi, beforeEach } from 'vitest'
import { mount, flushPromises } from '@vue/test-utils'
import { defineComponent, h } from 'vue'
import de from '@/../i18n/locales/de.json'

// Real German strings, so the assertions read like the screen.
function translate(key: string, params?: Record<string, unknown>): string {
  let node: any = de
  for (const part of key.split('.')) node = node?.[part]
  if (typeof node !== 'string') return key
  return node.replace(/\{(\w+)\}/g, (_: string, k: string) => String(params?.[k] ?? `{${k}}`))
}

const deleteMachine = vi.fn()

vi.mock('#imports', async () => {
  const vue = await import('vue')
  const chain: any = new Proxy(() => chain, {
    get: (_t, p) => (p === 'then' ? (r: any) => r({ data: null, error: null }) : chain),
  })
  return { ...vue, useI18n: () => ({ t: translate }), useSupabaseClient: () => ({ from: () => chain }) }
})
vi.mock('~/composables/useMachines', () => ({
  useMachines: () => ({ updateMachineSettings: vi.fn(), deleteMachine }),
}))
vi.mock('~/composables/useOrganization', async () => {
  const { ref } = await import('vue')
  return { useOrganization: () => ({ organization: ref(null) }) }
})
vi.mock('~/composables/useTaxSettings', () => ({ COUNTRY_OPTIONS: [] }))
vi.mock('~/components/LocationPicker.vue', () => ({ default: { template: '<div />' } }))
vi.mock('~/components/machine/TemperatureSensorsSettings.vue', () => ({ default: { template: '<div />' } }))
vi.mock('qrcode', () => ({ default: { toDataURL: () => Promise.resolve('') } }))
// The real dialog teleports into body; a plain open/closed wrapper is enough here.
vi.mock('~/components/ui/dialog', () => {
  const pass = (tag = 'div') => defineComponent({ setup: (_p, { slots }) => () => h(tag, slots.default?.()) })
  return {
    Dialog: defineComponent({
      props: { open: Boolean },
      setup: (p, { slots }) => () => (p.open ? h('section', { class: 'dialog' }, slots.default?.()) : null),
    }),
    DialogContent: pass(), DialogHeader: pass(), DialogTitle: pass('h2'),
    DialogFooter: pass(), DialogDescription: pass('p'),
  }
})

const Modal = (await import('../MachineSettingsModal.vue')).default

function mountModal(props: Record<string, unknown> = {}) {
  return mount(Modal, {
    props: { open: true, machineId: 'm1', initial: {}, publicListing: false, machineName: 'Testautomat', hasDevice: true, ...props },
    global: { stubs: { ClientOnly: { template: '<div><slot /></div>' } } },
  })
}

beforeEach(() => { deleteMachine.mockReset() })

describe('MachineSettingsModal — delete machine', () => {
  it('asks first and explains what is kept and what goes', async () => {
    const w = mountModal()
    await w.get('[data-testid="delete-machine"]').trigger('click')
    expect(deleteMachine).not.toHaveBeenCalled()
    const text = w.text()
    expect(text).toContain('„Testautomat“ löschen?')
    expect(text).toContain('Verkäufe des Geräts bleiben')
    expect(text).toContain('Das Gerät wird getrennt')
    expect(text).toContain('nicht rückgängig')
  })

  it('leaves out the device line when no device is assigned', async () => {
    const w = mountModal({ hasDevice: false })
    await w.get('[data-testid="delete-machine"]').trigger('click')
    expect(w.text()).not.toContain('Das Gerät wird getrennt')
  })

  it('deletes on confirm, closes and tells the page', async () => {
    deleteMachine.mockResolvedValue(undefined)
    const w = mountModal()
    await w.get('[data-testid="delete-machine"]').trigger('click')
    await w.get('[data-testid="confirm-delete-machine"]').trigger('click')
    await flushPromises()
    expect(deleteMachine).toHaveBeenCalledWith('m1')
    expect(w.emitted('deleted')).toHaveLength(1)
    expect(w.emitted('update:open')?.at(-1)).toEqual([false])
  })

  it('stays open and shows the error when the server refuses', async () => {
    deleteMachine.mockRejectedValue(new Error('only admins can delete machines'))
    const w = mountModal()
    await w.get('[data-testid="delete-machine"]').trigger('click')
    await w.get('[data-testid="confirm-delete-machine"]').trigger('click')
    await flushPromises()
    expect(w.emitted('deleted')).toBeUndefined()
    expect(w.text()).toContain('only admins can delete machines')
  })
})
