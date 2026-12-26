import { describe, it, expect, vi, beforeEach } from 'vitest'
import { createApp, defineComponent, h, nextTick, onMounted, onUnmounted, ref, watch, type Ref } from 'vue'

const rpc = vi.fn(async () => ({ data: [], error: null }))
vi.stubGlobal('ref', ref)
vi.stubGlobal('watch', watch)
vi.stubGlobal('onMounted', onMounted)
vi.stubGlobal('onUnmounted', onUnmounted)
vi.stubGlobal('useSupabaseClient', () => ({ rpc }))
vi.stubGlobal('useOrganization', () => ({ organization: ref(null) }))

const { useWhatsAppPresence } = await import('../useWhatsAppPresence')

function mount(id: Ref<string | null>) {
  const el = document.createElement('div')
  const app = createApp(defineComponent({
    setup() {
      useWhatsAppPresence(id)
      return () => h('div')
    },
  }))
  app.mount(el)
  return app
}
const states = () => rpc.mock.calls.map(([, args]: any) => [args.p_conversation_id, args.p_state])

describe('useWhatsAppPresence', () => {
  beforeEach(() => rpc.mockClear())

  it('reports the open chat as left when the page goes away', async () => {
    const id = ref<string | null>('c1')
    const app = mount(id)
    app.unmount()
    expect(states()).toContainEqual(['c1', 'left'])
  })

  // Leaving for another page: Nuxt gives the old page its mount-time route, so
  // the id reads null right before unmount and the pending watcher never runs.
  it('still leaves when the id vanished just before unmount', async () => {
    const id = ref<string | null>(null)
    const app = mount(id)
    id.value = 'c1'
    await nextTick()
    rpc.mockClear()
    id.value = null
    app.unmount()
    expect(states()).toContainEqual(['c1', 'left'])
  })

  it('leaves the previous chat when switching to another', async () => {
    const id = ref<string | null>('c1')
    mount(id)
    rpc.mockClear()
    id.value = 'c2'
    await nextTick()
    expect(states()).toEqual([['c1', 'left'], ['c2', 'viewing']])
  })
})
