import { onUnmounted } from 'vue'

/**
 * Collects cleanups for things created after an `await`.
 *
 * Vue ties `onUnmounted()` to the component being set up, and that link is
 * gone after the first `await` in an async `onMounted()`: the hook is dropped
 * (with a dev-only warning) and the realtime channel it should close stays
 * open. Call this synchronously in setup, then hand it the cleanups whenever
 * they exist. A cleanup added after the component is gone runs right away.
 */
export function useUnmountCleanup() {
  const cleanups: (() => unknown)[] = []
  let unmounted = false

  onUnmounted(() => {
    unmounted = true
    for (const cleanup of cleanups.splice(0)) cleanup()
  })

  return function addCleanup(cleanup: () => unknown) {
    if (unmounted) cleanup()
    else cleanups.push(cleanup)
  }
}
