import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2'

/**
 * Turns what a device reports after an OTA command into the status of its
 * newest `ota_updates` row.
 *
 * The device never names the update it is talking about, so the newest one is
 * meant. Each status can only follow certain others: a message delivered twice
 * or late changes nothing, and so notifies nobody a second time.
 */
export type OtaResult = 'installed' | 'failed' | 'rolled_back'

const MAY_FOLLOW: Record<OtaResult, string[]> = {
  installed: ['triggered'],
  failed: ['triggered'],
  // Usually the new firmware crashes before it can report anything. If it got
  // as far as "installed", the rollback comes afterwards.
  rolled_back: ['triggered', 'installed'],
}

/** `status` topic, e.g. "ota_failed". */
export function otaResultFromStatus(status: string): OtaResult | null {
  return status === 'ota_failed' ? 'failed' : null
}

/** `restart` topic, the restart reason. */
export function otaResultFromRestart(reason: string): OtaResult | null {
  if (reason === 'ota') return 'installed'
  if (reason === 'ota_rollback') return 'rolled_back'
  return null
}

export function mayFollow(result: OtaResult, current: string): boolean {
  return MAY_FOLLOW[result].includes(current)
}

/**
 * Stores the result. Returns the version label of the update, or null when
 * there was nothing to change.
 */
export async function recordOtaResult(
  adminClient: SupabaseClient,
  embeddedId: string,
  result: OtaResult,
  runningVersion: string | null,
): Promise<{ versionLabel: string } | null> {
  const { data: latest, error } = await adminClient
    .from('ota_updates')
    .select('id, status, firmware_versions(version_label)')
    .eq('embedded_id', embeddedId)
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  if (error) throw error
  if (!latest || !mayFollow(result, latest.status)) return null

  // The status in the filter decides between two deliveries at the same time.
  const { data: changed, error: updateErr } = await adminClient
    .from('ota_updates')
    .update({ status: result, finished_at: new Date().toISOString(), running_version: runningVersion })
    .eq('id', latest.id)
    .eq('status', latest.status)
    .select('id')
  if (updateErr) throw updateErr
  if (!changed?.length) return null

  const fw = latest.firmware_versions as unknown as { version_label: string } | null
  return { versionLabel: fw?.version_label ?? '?' }
}
