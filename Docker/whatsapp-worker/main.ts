/**
 * WhatsApp media worker: downloads and converts what customers send, converts
 * and sends what the team sends, deletes files whose message is gone.
 *
 * A container of its own because edge functions have neither the memory nor
 * ffmpeg. Pure outbound: it polls `whatsapp_claim_jobs`, nothing connects to it.
 */
import { Api } from './api.ts'
import { handle, type Job } from './jobs.ts'

const number = (name: string, fallback: number) => {
  const value = Number(Deno.env.get(name) || fallback)
  return Number.isFinite(value) && value >= 0 ? value : fallback
}
const required = (name: string) => {
  const value = Deno.env.get(name)
  if (!value) throw new Error(`${name} is not set`)
  return value
}

const api = new Api(required('SUPABASE_URL').replace(/\/$/, ''), required('SUPABASE_SERVICE_ROLE_KEY'))
const ENABLED = Deno.env.get('WHATSAPP_ENABLED') !== 'false'
const CONCURRENCY = Math.max(1, number('WHATSAPP_WORKER_CONCURRENCY', 2))
const PER_COMPANY = Math.max(1, number('WHATSAPP_JOBS_PER_COMPANY', 1))
const MAX_COMPANY_BYTES = number('WHATSAPP_MAX_STORAGE_MB_PER_COMPANY', 0) * 1024 * 1024
const POLL_MS = 2_000
const LOCK_SECONDS = 900
const ALIVE = Deno.env.get('WHATSAPP_ALIVE_FILE') ?? '/tmp/alive'

const running = new Map<string, Promise<void>>()
let stopping = false

async function claim() {
  const free = CONCURRENCY - running.size
  if (!ENABLED || free <= 0) return
  const jobs = await api.rpc<Job[]>('whatsapp_claim_jobs', {
    p_limit: free, p_per_company: PER_COMPANY, p_lock_seconds: LOCK_SECONDS,
  })
  for (const job of jobs) {
    // Ends before the lock does, so no second worker can pick it up meanwhile.
    const signal = AbortSignal.timeout((LOCK_SECONDS - 60) * 1000)
    running.set(job.id, handle(api, job, MAX_COMPANY_BYTES, signal)
      .catch((err) => console.error(`[worker] ${job.kind} ${job.message_id}:`, err instanceof Error ? err.message : err))
      .finally(() => running.delete(job.id)))
  }
}

async function cleanUp() {
  await api.rpc('whatsapp_housekeeping')
  const files = await api.select<{ path: string }>('whatsapp_file_deletions?select=path&order=created_at&limit=100')
  if (files.length === 0) return
  await api.removeFiles(files.map((f) => f.path))
  for (const { path } of files) await api.delete(`whatsapp_file_deletions?path=eq.${encodeURIComponent(path)}`)
}

for (const name of ['SIGTERM', 'SIGINT'] as const) Deno.addSignalListener(name, () => { stopping = true })

console.log(`[worker] started, ${CONCURRENCY} jobs at a time, ${PER_COMPANY} per company${ENABLED ? '' : ' (WhatsApp switched off)'}`)
let nextCleanUp = 0
let down = false
while (!stopping) {
  try {
    await claim()
    if (Date.now() >= nextCleanUp) {
      nextCleanUp = Date.now() + 60_000
      await cleanUp()
    }
    if (down) console.log('[worker] backend reachable again')
    down = false
    await Deno.writeTextFile(ALIVE, String(Date.now()))
  } catch (err) {
    if (!down) console.warn('[worker] backend not reachable:', err instanceof Error ? err.message : err)
    down = true
  }
  await new Promise((r) => setTimeout(r, down ? 10_000 : POLL_MS))
}

// Docker waits 60 s (stop_grace_period); what is not done by then is picked up
// again when its lock expires.
console.log(`[worker] stopping, finishing ${running.size} job(s)`)
await Promise.race([Promise.all(running.values()), new Promise((r) => setTimeout(r, 55_000))])
Deno.exit(0)
