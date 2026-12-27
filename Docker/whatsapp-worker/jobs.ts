/** The two kinds of work: fetch a customer's file, send one of ours. */
import {
  isMetaMediaUrl, mediaInfo, mediaMessage, sendMessage, sentMessageId, uploadMedia, type WhatsAppCredentials,
} from '../supabase/functions/_shared/whatsapp/client.ts'
import type { Api } from './api.ts'
import {
  audioDurationMs, isUniversalVideo, MAX_AV, MAX_DOCUMENT, MAX_IMAGE, MB, MediaError, probe, storedAs, toJpeg, toM4a, toMp4,
  toVoiceNote, videoThumb,
} from './media.ts'

export interface Job {
  id: string
  company_id: string
  message_id: string
  kind: 'download' | 'send'
  attempts: number
  handed_over_at: string | null
}

interface Message {
  id: string
  type: string
  body: string | null
  reply_to_wamid: string | null
  media_id: string | null
  media_path: string | null
  mime_type: string | null
  file_name: string | null
  whatsapp_conversations: { wa_id: string | null; wa_user_id: string | null }
  whatsapp_channels: { phone_number_id: string; enabled: boolean; whatsapp_secrets: { access_token: string } | null }
}

/** Trying again cannot help. The message is a code or Meta's own text. */
export class Permanent extends Error {
  constructor(message: string, readonly code: number | null = null) {
    super(message)
  }
}

const MAX_ATTEMPTS = { download: 12, send: 5 }

/** 20 s, 40 s, … at most an hour. */
export function retryDelaySeconds(attempts: number): number {
  return Math.min(3600, 10 * 2 ** attempts)
}

export async function handle(api: Api, job: Job, maxCompanyBytes: number, signal: AbortSignal): Promise<void> {
  const dir = await Deno.makeTempDir({ prefix: 'wa-' })
  try {
    const [message] = await api.select<Message>(
      `whatsapp_messages?id=eq.${job.message_id}&select=id,type,body,reply_to_wamid,media_id,media_path,mime_type,file_name,` +
        'whatsapp_conversations(wa_id,wa_user_id),whatsapp_channels(phone_number_id,enabled,whatsapp_secrets(access_token))',
    )
    if (!message) return // deleted meanwhile, the job went with it
    const secrets = message.whatsapp_channels.whatsapp_secrets
    if (!secrets) throw new Permanent('channel_disabled')
    const creds = { phoneNumberId: message.whatsapp_channels.phone_number_id, accessToken: secrets.access_token }

    if (job.kind === 'download') await receive(api, job, message, creds, dir, maxCompanyBytes, signal)
    else await send(api, job, message, creds, dir, signal)
    await api.delete(`whatsapp_jobs?id=eq.${job.id}`)
  } catch (err) {
    await fail(api, job, err)
  } finally {
    await Deno.remove(dir, { recursive: true }).catch(() => {})
  }
}

async function fail(api: Api, job: Job, err: unknown) {
  const text = err instanceof Error ? err.message : String(err)
  const final = err instanceof Permanent || job.attempts >= MAX_ATTEMPTS[job.kind]
  console.warn(`[worker] ${job.kind} ${job.message_id} attempt ${job.attempts}${final ? ' (gave up)' : ''}: ${text.slice(0, 300)}`)
  if (!final) {
    await api.update(`whatsapp_jobs?id=eq.${job.id}`, {
      locked_until: null, last_error: text.slice(0, 500),
      next_attempt_at: new Date(Date.now() + retryDelaySeconds(job.attempts) * 1000).toISOString(),
    })
    return
  }
  if (job.kind === 'download') {
    await api.update(`whatsapp_messages?id=eq.${job.message_id}`, { media_status: 'failed' })
  } else {
    await api.update(`whatsapp_messages?id=eq.${job.message_id}`, { media_status: 'ready' })
    await api.rpc('whatsapp_finish_send', {
      p_message_id: job.message_id, p_status: 'failed',
      p_error_code: err instanceof Permanent ? err.code : null, p_error_text: text.slice(0, 500),
    })
  }
  await api.delete(`whatsapp_jobs?id=eq.${job.id}`)
}

/** A conversion that fails must not cost the original file. */
async function optional<T>(what: string, step: () => Promise<T>): Promise<T | null> {
  try {
    return await step()
  } catch (err) {
    if (!(err instanceof MediaError)) throw err
    console.warn(`[worker] ${what} skipped: ${err.message}`)
    return null
  }
}

// ── Incoming ────────────────────────────────────────────────────────────────

async function receive(
  api: Api, job: Job, message: Message, creds: WhatsAppCredentials, dir: string, maxCompanyBytes: number, signal: AbortSignal,
) {
  if (!message.media_id) throw new Permanent('no media id')
  if (maxCompanyBytes > 0 && await api.rpc<number>('whatsapp_storage_bytes', { p_company_id: job.company_id }) >= maxCompanyBytes) {
    throw new Permanent('storage_full')
  }
  const info = await mediaInfo(creds, message.media_id)
  if (info.outcome === 'rejected') {
    // 190 = expired token: works again once an admin has entered a new one.
    if (info.code === 190) throw new Error('access token expired')
    throw new Permanent(info.message, info.code)
  }
  if (info.outcome !== 'ok') throw new Error(info.message)
  if (!isMetaMediaUrl(info.data.url)) throw new Permanent('unexpected download address')

  const original = `${dir}/original`
  const { size, sha256 } = await fetchFile(info.data.url, creds.accessToken, original, signal)
  const expected = typeof info.data.sha256 === 'string' ? info.data.sha256.toLowerCase() : ''
  if (/^[0-9a-f]{64}$/.test(expected) && expected !== sha256) throw new Error('checksum mismatch')

  const base = `${job.company_id}/${message.id}`
  const uploaded: string[] = []
  const put = async (name: string, file: string, contentType: string) => {
    await api.upload(`${base}/${name}`, file, contentType, signal)
    uploaded.push(`${base}/${name}`)
    return `${base}/${name}`
  }
  const { ext, contentType } = storedAs(message.mime_type)
  const patch: Record<string, unknown> = { media_status: 'ready', file_size: size }
  patch.media_path = await put(`original.${ext}`, original, contentType)
  Object.assign(patch, await derive(message.type, original, size, dir, put, signal))

  if (await api.update(`whatsapp_messages?id=eq.${message.id}`, patch) === 0) await api.removeFiles(uploaded)
}

/** Versions every phone and browser can play, plus preview and length. */
async function derive(
  type: string, file: string, size: number, dir: string,
  put: (name: string, file: string, contentType: string) => Promise<string>, signal: AbortSignal,
): Promise<Record<string, unknown>> {
  const out: Record<string, unknown> = {}
  if (type === 'voice' || type === 'audio') {
    await optional('m4a', async () => {
      await toM4a(file, `${dir}/play.m4a`, signal)
      out.duration_ms = await audioDurationMs(`${dir}/play.m4a`, signal)
      out.playback_path = await put('play.m4a', `${dir}/play.m4a`, 'audio/mp4')
    })
  } else if (type === 'video') {
    const info = await optional('probe', () => probe(file, signal))
    if (info) {
      out.duration_ms = info.durationMs
      await optional('preview', async () => {
        await videoThumb(file, `${dir}/thumb.jpg`, info.durationMs, signal)
        out.thumb_path = await put('thumb.jpg', `${dir}/thumb.jpg`, 'image/jpeg')
      })
      if (!isUniversalVideo(info)) {
        await optional('mp4', async () => {
          await toMp4(file, `${dir}/play.mp4`, info.durationMs, 48 * MB, signal)
          out.playback_path = await put('play.mp4', `${dir}/play.mp4`, 'video/mp4')
        })
      }
    }
  } else if (type === 'image' && size > 200_000) {
    await optional('preview', async () => {
      await toJpeg(file, `${dir}/thumb.jpg`, 800, signal)
      out.thumb_path = await put('thumb.jpg', `${dir}/thumb.jpg`, 'image/jpeg')
    })
  }
  return out
}

async function fetchFile(url: string, token: string, target: string, signal: AbortSignal) {
  // Redirects would carry the token to an unchecked host.
  const response = await fetch(url, { headers: { Authorization: `Bearer ${token}` }, redirect: 'manual', signal })
  if (!response.ok || !response.body) {
    await response.body?.cancel()
    throw new Error(`media download: HTTP ${response.status}`)
  }
  const { createHash } = await import('node:crypto')
  const hash = createHash('sha256')
  let size = 0
  const file = await Deno.create(target)
  await response.body.pipeThrough(new TransformStream<Uint8Array, Uint8Array>({
    transform(chunk, controller) {
      size += chunk.byteLength
      if (size > MAX_DOCUMENT + MB) throw new Permanent('file too large')
      hash.update(chunk)
      controller.enqueue(chunk)
    },
  })).pipeTo(file.writable)
  return { size, sha256: hash.digest('hex') }
}

// ── Outgoing ────────────────────────────────────────────────────────────────

async function send(api: Api, job: Job, message: Message, creds: WhatsAppCredentials, dir: string, signal: AbortSignal) {
  if (job.handed_over_at) {
    // We died between handing over and noting the answer: may have arrived.
    await api.rpc('whatsapp_finish_send', { p_message_id: message.id, p_status: 'unknown' })
    return
  }
  if (!message.whatsapp_channels.enabled) throw new Permanent('channel_disabled')
  if (!message.media_path) throw new Permanent('file_not_found')
  const type = message.type as 'image' | 'video' | 'voice' | 'document'

  const original = `${dir}/original`
  await api.download(message.media_path, original, signal)
  const prepared = await prepare(type, original, message, dir, signal)

  const folder = message.media_path.slice(0, message.media_path.lastIndexOf('/'))
  const put = async (name: string, file: string, contentType: string) => {
    await api.upload(`${folder}/${name}`, file, contentType, signal)
    return `${folder}/${name}`
  }
  const size = (await Deno.stat(original)).size
  const patch = { media_status: 'ready', ...await derive(type, original, size, dir, put, signal) }

  const media = await uploadMedia(creds, await blob(prepared.file), prepared.mimeType, prepared.fileName, 5 * 60_000)
  if (media.outcome === 'rejected') throw new Permanent(media.message, media.code)
  if (media.outcome !== 'ok' || typeof media.data.id !== 'string') throw new Error('upload to Meta failed')

  await api.update(`whatsapp_messages?id=eq.${message.id}`, patch)
  if (await api.update(`whatsapp_jobs?id=eq.${job.id}`, { handed_over_at: new Date().toISOString() }) === 0) return

  // From here on nothing may lead to a second delivery.
  const result = await sendMessage(creds, mediaMessage(
    { waId: message.whatsapp_conversations.wa_id, userId: message.whatsapp_conversations.wa_user_id },
    { type, id: media.data.id, caption: message.body, fileName: message.file_name },
    message.reply_to_wamid,
  ))
  const wamid = result.outcome === 'ok' ? sentMessageId(result.data) : null
  const finish = () =>
    api.rpc('whatsapp_finish_send', {
      p_message_id: message.id,
      p_status: result.outcome === 'rejected' ? 'failed' : wamid ? 'sent' : 'unknown',
      p_wamid: wamid,
      p_error_code: result.outcome === 'rejected' ? result.code : null,
      p_error_text: result.outcome === 'ok' ? null : result.message,
    })
  for (let i = 0; ; i++) {
    try {
      await finish()
      break
    } catch (err) {
      if (i === 4) throw err
      await new Promise((r) => setTimeout(r, 1000 * 2 ** i))
    }
  }
}

const blob = async (path: string) => new Blob([await Deno.readFile(path)])

/** Brings the file into a form and size Meta accepts. */
export async function prepare(
  type: 'image' | 'video' | 'voice' | 'document', original: string,
  message: { mime_type: string | null; file_name: string | null }, dir: string, signal: AbortSignal,
): Promise<{ file: string; mimeType: string; fileName: string }> {
  const { size } = await Deno.stat(original)
  try {
    if (type === 'voice') {
      await toVoiceNote(original, `${dir}/voice.ogg`, signal)
      if ((await Deno.stat(`${dir}/voice.ogg`)).size > MAX_AV) throw new Permanent('file_too_large')
      return { file: `${dir}/voice.ogg`, mimeType: 'audio/ogg', fileName: 'voice.ogg' }
    }
    if (type === 'image') {
      const info = await probe(original, signal)
      if (size <= MAX_IMAGE && (info.videoCodec === 'mjpeg' || info.videoCodec === 'png')) {
        const png = info.videoCodec === 'png'
        return { file: original, mimeType: png ? 'image/png' : 'image/jpeg', fileName: png ? 'image.png' : 'image.jpg' }
      }
      await toJpeg(original, `${dir}/image.jpg`, 2560, signal)
      if ((await Deno.stat(`${dir}/image.jpg`)).size > MAX_IMAGE) throw new Permanent('file_too_large')
      return { file: `${dir}/image.jpg`, mimeType: 'image/jpeg', fileName: 'image.jpg' }
    }
    if (type === 'video') {
      const info = await probe(original, signal)
      if (size <= MAX_AV && isUniversalVideo(info)) return { file: original, mimeType: 'video/mp4', fileName: 'video.mp4' }
      await toMp4(original, `${dir}/video.mp4`, info.durationMs, MAX_AV, signal)
      if ((await Deno.stat(`${dir}/video.mp4`)).size > MAX_AV) throw new Permanent('file_too_large')
      return { file: `${dir}/video.mp4`, mimeType: 'video/mp4', fileName: 'video.mp4' }
    }
  } catch (err) {
    // Broken or unknown format: the same file fails the same way next time.
    if (err instanceof MediaError && !signal.aborted) {
      throw new Permanent(err.message === 'video_too_long' ? 'video_too_long' : 'unsupported_file')
    }
    throw err
  }
  if (size > MAX_DOCUMENT) throw new Permanent('file_too_large')
  return {
    file: original, mimeType: message.mime_type || 'application/octet-stream', fileName: message.file_name || 'document',
  }
}
