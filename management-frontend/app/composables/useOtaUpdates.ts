import type { OtaUpdate } from '@/lib/otaUpdates'

const LIMIT = 10

/** The newest OTA updates of the company with their result, followed live. */
export function useOtaUpdates() {
  const supabase = useSupabaseClient()
  const updates = ref<OtaUpdate[]>([])

  async function fetchUpdates() {
    const { data, error } = await (supabase as any)
      .from('ota_updates')
      .select('id, created_at, finished_at, status, running_version, embedded_id, firmware_versions(version_label), embeddeds(name, subdomain)')
      .order('created_at', { ascending: false })
      .limit(LIMIT)
    if (error) {
      // Keep what is shown: the list is an extra on the firmware page.
      console.error('Failed to load OTA updates:', error)
      return
    }
    updates.value = data ?? []
  }

  /** Reads again on every change: the row alone lacks the version and device names. */
  function subscribe() {
    const channel = (supabase as any)
      .channel('ota-updates')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'ota_updates' }, () => { void fetchUpdates() })
      .subscribe()
    return () => (supabase as any).removeChannel(channel)
  }

  return { updates, fetchUpdates, subscribe }
}
