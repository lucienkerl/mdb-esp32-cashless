/**
 * ffmpeg/ffprobe wrappers. The files come from strangers, so: no shell, no
 * inherited environment (it holds the service role key), only local files, only
 * known container formats (a playlist could otherwise pull in other files),
 * and a time limit on every call.
 */

const INPUT_FORMATS =
  'mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,ogg,mp3,aac,amr,wav,flac,avi,mpegts,' +
  'image2,jpeg_pipe,png_pipe,webp_pipe,bmp_pipe,tiff_pipe,gif'
const INPUT = ['-protocol_whitelist', 'file', '-format_whitelist', INPUT_FORMATS, '-max_pixels', '100000000']

export const MB = 1024 * 1024
/** Meta's limits for outgoing media. */
export const MAX_IMAGE = 5 * MB
export const MAX_AV = 16 * MB
export const MAX_DOCUMENT = 100 * MB

export class MediaError extends Error {}

async function run(command: string, args: string[], signal: AbortSignal, timeoutMs: number): Promise<string> {
  const child = new Deno.Command(command, {
    args, stdin: 'null', stdout: 'piped', stderr: 'piped',
    clearEnv: true, env: { PATH: '/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin' },
    signal: AbortSignal.any([signal, AbortSignal.timeout(timeoutMs)]),
  }).spawn()
  const { success, stdout, stderr } = await child.output()
  if (!success) {
    const reason = new TextDecoder().decode(stderr).trim().split('\n').pop() ?? ''
    throw new MediaError(`${command}: ${reason.slice(0, 200) || 'failed'}`)
  }
  return new TextDecoder().decode(stdout)
}

const ffmpeg = (input: string, args: string[], output: string, signal: AbortSignal, before: string[] = []) =>
  run('ffmpeg', ['-v', 'error', '-nostdin', '-y', '-threads', '2', ...before, ...INPUT, '-i', input,
    '-map_metadata', '-1', ...args, '-threads', '2', output], signal, 5 * 60_000)

export interface Probe {
  format: string
  durationMs: number | null
  videoCodec: string | null
  pixelFormat: string | null
  audioCodec: string | null
}

export async function probe(path: string, signal: AbortSignal): Promise<Probe> {
  const raw = JSON.parse(await run('ffprobe', ['-v', 'error', ...INPUT, '-of', 'json',
    '-show_entries', 'format=format_name,duration:stream=codec_type,codec_name,pix_fmt,duration:stream_disposition=attached_pic', path],
    signal, 30_000))
  type Stream = { codec_type?: string; codec_name?: string; pix_fmt?: string; duration?: string; disposition?: { attached_pic?: number } }
  const streams: Stream[] = raw.streams ?? []
  const video = streams.find((s) => s.codec_type === 'video' && !s.disposition?.attached_pic)
  const audio = streams.find((s) => s.codec_type === 'audio')
  const seconds = Number(raw.format?.duration ?? audio?.duration ?? video?.duration)
  return {
    format: String(raw.format?.format_name ?? ''),
    durationMs: Number.isFinite(seconds) && seconds > 0 ? Math.min(Math.round(seconds * 1000), 2 ** 31 - 1) : null,
    videoCodec: video?.codec_name ?? null,
    pixelFormat: video?.pix_fmt ?? null,
    audioCodec: audio?.codec_name ?? null,
  }
}

/** Length of an audio file; browsers record WebM without writing it down. */
export async function audioDurationMs(m4a: string, signal: AbortSignal): Promise<number | null> {
  return (await probe(m4a, signal)).durationMs
}

/** Plays on every phone and in every browser as it is. */
export function isUniversalVideo(p: Probe): boolean {
  return p.format.includes('mp4') && p.videoCodec === 'h264' && p.pixelFormat === 'yuv420p' &&
    (p.audioCodec === null || p.audioCodec === 'aac')
}

export const toM4a = (input: string, output: string, signal: AbortSignal) =>
  ffmpeg(input, ['-vn', '-map', '0:a:0', '-ac', '1', '-ar', '44100', '-c:a', 'aac', '-b:a', '64k',
    '-movflags', '+faststart', '-f', 'mp4'], output, signal)

/** What WhatsApp shows as a voice message: Ogg/Opus, mono. */
export const toVoiceNote = (input: string, output: string, signal: AbortSignal) =>
  ffmpeg(input, ['-vn', '-map', '0:a:0', '-ac', '1', '-ar', '48000', '-c:a', 'libopus', '-b:a', '32k',
    '-application', 'voip', '-f', 'ogg'], output, signal)

/** Bit rate that keeps a video of this length below `maxBytes`; null = too long to look acceptable. */
export function videoBitrate(durationMs: number, maxBytes: number): number | null {
  const audio = 96_000
  const total = (maxBytes * 8 * 0.92) / (durationMs / 1000)
  const video = Math.min(2_500_000, Math.floor(total - audio))
  return video >= 200_000 ? video : null
}

export async function toMp4(input: string, output: string, durationMs: number | null, maxBytes: number, signal: AbortSignal) {
  if (!durationMs) throw new MediaError('video without a duration')
  const rate = videoBitrate(durationMs, maxBytes)
  if (!rate) throw new MediaError('video_too_long')
  const side = rate < 700_000 ? 640 : 1280
  await ffmpeg(input, ['-map', '0:v:0', '-map', '0:a:0?',
    '-vf', `scale='min(${side},iw)':'min(${side},ih)':force_original_aspect_ratio=decrease:force_divisible_by=2`,
    '-r', '30', '-c:v', 'libx264', '-preset', 'veryfast', '-profile:v', 'main', '-pix_fmt', 'yuv420p',
    '-b:v', String(rate), '-maxrate', String(rate), '-bufsize', String(rate * 2),
    '-c:a', 'aac', '-ac', '2', '-b:a', '96k', '-movflags', '+faststart', '-f', 'mp4'], output, signal)
}

export const toJpeg = (input: string, output: string, side: number, signal: AbortSignal, before: string[] = []) =>
  ffmpeg(input, ['-frames:v', '1', '-vf',
    `scale='min(${side},iw)':'min(${side},ih)':force_original_aspect_ratio=decrease`,
    '-q:v', '4', '-c:v', 'mjpeg', '-pix_fmt', 'yuvj420p', '-f', 'image2'], output, signal, before)

/** A frame shortly after the start, where most videos are no longer black. */
export const videoThumb = (input: string, output: string, durationMs: number | null, signal: AbortSignal) =>
  toJpeg(input, output, 640, signal, ['-ss', durationMs && durationMs > 2000 ? '0.7' : '0'])

const EXTENSIONS: Record<string, string> = {
  'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'video/mp4': 'mp4', 'video/3gpp': '3gp',
  'audio/ogg': 'ogg', 'audio/mpeg': 'mp3', 'audio/mp4': 'm4a', 'audio/aac': 'aac', 'audio/amr': 'amr',
  'application/pdf': 'pdf',
}

/**
 * Name and content type a customer's file is stored under. Anything a browser
 * could run (HTML, SVG, …) is stored as a plain download: signed URLs live on
 * the API's own origin.
 */
export function storedAs(mimeType: string | null): { ext: string; contentType: string } {
  const type = (mimeType ?? '').toLowerCase().split(';')[0].trim()
  const ext = EXTENSIONS[type]
  return ext ? { ext, contentType: type } : { ext: 'bin', contentType: 'application/octet-stream' }
}
