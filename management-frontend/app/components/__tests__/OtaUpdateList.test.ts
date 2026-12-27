import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { flushPromises, mount } from '@vue/test-utils'
import { computed, onMounted, onUnmounted, ref } from 'vue'
import en from '@/../i18n/locales/en.json'

function translate(key: string, params?: Record<string, unknown>): string {
  let node: any = en
  for (const part of key.split('.')) node = node?.[part]
  if (typeof node !== 'string') return key
  return node.replace(/\{(\w+)\}/g, (_: string, k: string) => String(params?.[k] ?? `{${k}}`))
}

let rows: any[] = []
let onChange: () => void = () => {}
const removeChannel = vi.fn()
const query: any = { select: () => query, order: () => query, limit: () => Promise.resolve({ data: rows, error: null }) }
const channel: any = { on: (_e: string, _f: unknown, cb: () => void) => { onChange = cb; return channel }, subscribe: () => channel }

for (const [name, value] of Object.entries({ ref, computed, onMounted, onUnmounted })) vi.stubGlobal(name, value)
vi.stubGlobal('useI18n', () => ({ t: translate }))
vi.stubGlobal('useSupabaseClient', () => ({ from: () => query, channel: () => channel, removeChannel }))

const { useOtaUpdates } = await import('@/composables/useOtaUpdates')
vi.stubGlobal('useOtaUpdates', useOtaUpdates)
const OtaUpdateList = (await import('../firmware/OtaUpdateList.vue')).default

const update = (patch: Record<string, unknown>) => ({
  id: 'u1', created_at: new Date().toISOString(), finished_at: null, status: 'triggered', running_version: null,
  embedded_id: 'd1', firmware_versions: { version_label: 'v2' }, embeddeds: { name: null, subdomain: 7 }, ...patch,
})

describe('OtaUpdateList', () => {
  beforeEach(() => { vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] }) })
  afterEach(() => { vi.useRealTimers() })

  it('shows a rollback as soon as the device reports it, with the version that runs', async () => {
    rows = [update({})]
    const w = mount(OtaUpdateList, { props: { deviceNames: new Map([['d1', 'Lobby']]) } })
    await flushPromises()
    expect(w.text()).toContain('Lobby')
    expect(w.text()).toContain('In progress')

    rows = [update({ status: 'rolled_back', running_version: 'v1' })]
    onChange()
    await flushPromises()
    expect(w.text()).toContain('Rolled back')
    expect(w.text()).toContain('Running: v1')
    w.unmount()
    expect(removeChannel).toHaveBeenCalledTimes(1)
  })

  it('stops waiting while the page stays open', async () => {
    rows = [update({})]
    const w = mount(OtaUpdateList, { props: { deviceNames: new Map() } })
    await flushPromises()
    expect(w.text()).toContain('#7')
    await vi.advanceTimersByTimeAsync(16 * 60_000)
    expect(w.text()).toContain('No response')
    w.unmount()
  })
})
