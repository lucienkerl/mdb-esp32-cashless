import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts'
import { mayFollow, otaResultFromRestart, otaResultFromStatus, recordOtaResult } from './ota-result.ts'

Deno.test('only OTA reports count as a result', () => {
  assertEquals(otaResultFromStatus('ota_failed'), 'failed')
  // "installed" comes from the restart: ota_success is sent before the reboot.
  for (const s of ['online', 'offline', 'ota_updating', 'ota_success']) assertEquals(otaResultFromStatus(s), null)
  assertEquals(otaResultFromRestart('ota'), 'installed')
  assertEquals(otaResultFromRestart('ota_rollback'), 'rolled_back')
  for (const r of ['power_on', 'panic', 'config']) assertEquals(otaResultFromRestart(r), null)
})

Deno.test('a rollback may follow "installed", nothing follows a failure', () => {
  assertEquals(mayFollow('rolled_back', 'triggered'), true)
  assertEquals(mayFollow('rolled_back', 'installed'), true)
  assertEquals(mayFollow('installed', 'rolled_back'), false)
  assertEquals(mayFollow('rolled_back', 'rolled_back'), false)
  assertEquals(mayFollow('failed', 'failed'), false)
})

/** Just enough of the client for recordOtaResult, over one row. */
function fakeClient(row: Record<string, unknown> | null) {
  const from = () => {
    let patch: Record<string, unknown> | null = null
    const filters: Record<string, unknown> = {}
    // deno-lint-ignore no-explicit-any
    const q: any = {
      select: () => q,
      order: () => q,
      limit: () => q,
      eq: (k: string, v: unknown) => { filters[k] = v; return q },
      update: (p: Record<string, unknown>) => { patch = p; return q },
      maybeSingle: () => Promise.resolve({ data: row && { ...row }, error: null }),
      then: (resolve: (v: unknown) => void) => {
        const hit = row && filters.id === row.id && filters.status === row.status
        if (hit) Object.assign(row!, patch)
        resolve({ data: hit ? [{ id: row!.id }] : [], error: null })
      },
    }
    return q
  }
  // deno-lint-ignore no-explicit-any
  return { from } as any
}

Deno.test('a result is stored once, a repeated message changes nothing', async () => {
  const row = { id: 'u1', status: 'triggered', firmware_versions: { version_label: 'v2' } } as Record<string, unknown>
  const client = fakeClient(row)
  assertEquals(await recordOtaResult(client, 'd1', 'installed', 'v2'), { versionLabel: 'v2' })
  assertEquals(await recordOtaResult(client, 'd1', 'rolled_back', 'v1'), { versionLabel: 'v2' })
  assertEquals([row.status, row.running_version], ['rolled_back', 'v1'])
  assertEquals(await recordOtaResult(client, 'd1', 'rolled_back', 'v1'), null)
})

Deno.test('a device without an update is ignored', async () => {
  assertEquals(await recordOtaResult(fakeClient(null), 'd1', 'rolled_back', 'v1'), null)
})
