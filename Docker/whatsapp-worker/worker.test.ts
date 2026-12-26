import { assert, assertEquals, assertRejects, assertThrows } from 'jsr:@std/assert'
import { encodePath } from './api.ts'
import { Permanent, prepare, retryDelaySeconds } from './jobs.ts'
import { isUniversalVideo, MAX_AV, MediaError, probe, storedAs, toM4a, videoBitrate, videoThumb } from './media.ts'

const signal = AbortSignal.timeout(120_000)
const dir = await Deno.makeTempDir()
const none = { mime_type: null, file_name: null }

async function make(name: string, ...args: string[]) {
  const { success, stderr } = await new Deno.Command('ffmpeg', { args: ['-v', 'error', '-y', ...args, `${dir}/${name}`] }).output()
  assert(success, new TextDecoder().decode(stderr))
  return `${dir}/${name}`
}
const tone = ['-f', 'lavfi', '-i', 'sine=frequency=440:duration=3']
const picture = (size = '320x240', seconds = 3) => ['-f', 'lavfi', '-i', `testsrc=size=${size}:rate=10:duration=${seconds}`]
const sub = async () => await Deno.makeTempDir({ dir })

Deno.test('a WhatsApp voice message becomes playable M4A with a length', async () => {
  const ogg = await make('in.ogg', ...tone, '-c:a', 'libopus')
  await toM4a(ogg, `${dir}/out.m4a`, signal)
  const p = await probe(`${dir}/out.m4a`, signal)
  assertEquals([p.audioCodec, p.videoCodec], ['aac', null])
  assert(Math.abs(p.durationMs! - 3000) < 150, String(p.durationMs))
})

Deno.test('recordings of all clients become Ogg/Opus mono', async () => {
  for (const [name, codec] of [['a.webm', 'libopus'], ['a.m4a', 'aac']]) {
    const out = await prepare('voice', await make(name, ...tone, '-ac', '2', '-c:a', codec), none, await sub(), signal)
    const p = await probe(out.file, signal)
    assertEquals([p.audioCodec, p.format, out.mimeType], ['opus', 'ogg', 'audio/ogg'])
  }
})

Deno.test('HEVC video becomes H.264/AAC, a fitting MP4 stays untouched', async () => {
  const hevc = await make('h.mov', ...picture('640x480'), ...tone, '-c:v', 'libx265', '-x265-params', 'log-level=none', '-c:a', 'aac')
  assert(!isUniversalVideo(await probe(hevc, signal)))
  const out = await prepare('video', hevc, none, await sub(), signal)
  assert(isUniversalVideo(await probe(out.file, signal)))
  assert((await Deno.stat(out.file)).size <= MAX_AV)

  const fine = await make('f.mp4', ...picture(), '-c:v', 'libx264', '-pix_fmt', 'yuv420p')
  assertEquals((await prepare('video', fine, none, await sub(), signal)).file, fine)
  await videoThumb(fine, `${dir}/t.jpg`, 3000, signal)
  assertEquals((await probe(`${dir}/t.jpg`, signal)).videoCodec, 'mjpeg')
})

Deno.test('images: JPEG stays, WebP becomes JPEG', async () => {
  const jpg = await make('i.jpg', ...picture(), '-frames:v', '1')
  assertEquals((await prepare('image', jpg, none, await sub(), signal)).file, jpg)
  const out = await prepare('image', await make('i.webp', ...picture(), '-frames:v', '1'), none, await sub(), signal)
  assertEquals([(await probe(out.file, signal)).videoCodec, out.mimeType], ['mjpeg', 'image/jpeg'])
})

Deno.test('broken files are given up at once', async () => {
  await Deno.writeFile(`${dir}/broken`, crypto.getRandomValues(new Uint8Array(5000)))
  for (const type of ['voice', 'image', 'video'] as const) {
    await assertRejects(async () => prepare(type, `${dir}/broken`, none, await sub(), signal), Permanent, 'unsupported_file')
  }
})

Deno.test('a playlist cannot pull in other files', async () => {
  const secret = await make('secret.ts', ...picture(), '-c:v', 'libx264')
  for (const text of [`#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXTINF:3,\n${secret}\n#EXT-X-ENDLIST\n`, `ffconcat version 1.0\nfile '${secret}'\n`]) {
    await Deno.writeTextFile(`${dir}/evil`, text)
    await assertRejects(() => probe(`${dir}/evil`, signal), MediaError)
  }
})

Deno.test('documents keep name and type', async () => {
  await Deno.writeTextFile(`${dir}/doc`, 'x')
  assertEquals(await prepare('document', `${dir}/doc`, { mime_type: 'application/pdf', file_name: 'Rechnung.pdf' }, dir, signal),
    { file: `${dir}/doc`, mimeType: 'application/pdf', fileName: 'Rechnung.pdf' })
})

Deno.test('nothing a browser could run is stored with its own type', () => {
  assertEquals(storedAs('audio/ogg; codecs=opus'), { ext: 'ogg', contentType: 'audio/ogg' })
  for (const t of ['text/html', 'image/svg+xml', 'application/xhtml+xml', null]) {
    assertEquals(storedAs(t), { ext: 'bin', contentType: 'application/octet-stream' })
  }
})

Deno.test('bit rate and retry times', () => {
  assertEquals(videoBitrate(10_000, MAX_AV), 2_500_000)
  assert(videoBitrate(5 * 60_000, MAX_AV)! < 400_000)
  assertEquals(videoBitrate(30 * 60_000, MAX_AV), null)
  assertEquals([1, 2, 12].map(retryDelaySeconds), [20, 40, 3600])
})

Deno.test('a file path cannot leave its folder', () => {
  assertEquals(encodePath('co/outgoing/id/Foto 1.jpg'), 'co/outgoing/id/Foto%201.jpg')
  for (const path of ['co/outgoing/../../other/a.jpg', 'co/./a.jpg', 'co//a.jpg']) {
    assertThrows(() => encodePath(path), Error, 'invalid file path')
  }
})
