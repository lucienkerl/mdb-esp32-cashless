/**
 * State of an OTA update as shown on the firmware page. The backend sets
 * `ota_updates.status` from what the device reports
 * (`functions/mqtt-webhook/ota-result.ts`).
 */
export interface OtaUpdate {
  id: string
  created_at: string
  finished_at: string | null
  status: string
  running_version: string | null
  embedded_id: string
  firmware_versions: { version_label: string } | null
  embeddeds: { name: string | null, subdomain: number | null } | null
}

export type OtaUpdateState = 'inProgress' | 'noResponse' | 'installed' | 'failed' | 'rolledBack' | 'unknown'

/** A device that is online answers within a few minutes, also over cellular. */
export const OTA_RESPONSE_MS = 15 * 60 * 1000

export function otaUpdateState(update: Pick<OtaUpdate, 'status' | 'created_at'>, now = Date.now()): OtaUpdateState {
  switch (update.status) {
    case 'installed': return 'installed'
    case 'failed': return 'failed'
    case 'rolled_back': return 'rolledBack'
    case 'unknown': return 'unknown'
    default: return now - Date.parse(update.created_at) > OTA_RESPONSE_MS ? 'noResponse' : 'inProgress'
  }
}

export function isOtaProblem(state: OtaUpdateState): boolean {
  return state === 'failed' || state === 'rolledBack'
}
