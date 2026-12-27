import { describe, it, expect, vi } from 'vitest'
import { createApp, defineComponent, h, onMounted } from 'vue'
import { useUnmountCleanup } from '../useUnmountCleanup'

function mountWith(gate: Promise<void>, cleanup: () => void) {
  const app = createApp(defineComponent({
    setup() {
      const addCleanup = useUnmountCleanup()
      onMounted(async () => {
        await gate
        addCleanup(cleanup)
      })
      return () => h('div')
    },
  }))
  app.mount(document.createElement('div'))
  return app
}

describe('useUnmountCleanup', () => {
  it('runs a cleanup added after an await exactly once, on unmount', async () => {
    const cleanup = vi.fn()
    const app = mountWith(Promise.resolve(), cleanup)
    await new Promise(r => setTimeout(r))
    expect(cleanup).not.toHaveBeenCalled()
    app.unmount()
    expect(cleanup).toHaveBeenCalledTimes(1)
  })

  it('runs it right away when the component left during the await', async () => {
    const cleanup = vi.fn()
    let open!: () => void
    const app = mountWith(new Promise<void>((r) => { open = r }), cleanup)
    app.unmount()
    expect(cleanup).not.toHaveBeenCalled()
    open()
    await new Promise(r => setTimeout(r))
    expect(cleanup).toHaveBeenCalledTimes(1)
  })
})
