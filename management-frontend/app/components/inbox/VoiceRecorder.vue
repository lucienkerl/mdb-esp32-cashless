<script setup lang="ts">
import { IconSend, IconTrash } from '@tabler/icons-vue'
import { onMounted, onUnmounted, ref } from 'vue'
import { formatDuration, MAX_VOICE_MS } from '~/lib/whatsapp'

const emit = defineEmits<{ done: [file: File, durationMs: number], cancel: [], error: [code: 'mic_denied' | 'mic_unavailable'] }>()
const { t } = useI18n()

const elapsed = ref(0)
const ready = ref(false)
let stream: MediaStream | null = null
let recorder: MediaRecorder | null = null
let chunks: Blob[] = []
let startedAt = 0
let ticker: ReturnType<typeof setInterval> | undefined
let result: 'send' | 'cancel' = 'cancel'
let gone = false

function release() {
  clearInterval(ticker)
  stream?.getTracks().forEach(track => track.stop())
  stream = null
}

onMounted(async () => {
  try {
    if (!navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === 'undefined') throw new Error('unsupported')
    stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } })
    if (gone) return release()
    const mimeType = ['audio/webm;codecs=opus', 'audio/mp4', 'audio/ogg;codecs=opus'].find(m => MediaRecorder.isTypeSupported(m))
    recorder = new MediaRecorder(stream, { ...(mimeType ? { mimeType } : {}), audioBitsPerSecond: 48_000 })
    recorder.ondataavailable = (e) => { if (e.data.size) chunks.push(e.data) }
    recorder.onstop = () => {
      release()
      const type = (recorder!.mimeType || 'audio/webm').split(';')[0]!
      if (result !== 'send' || !chunks.length) return
      const ext = type.includes('mp4') ? 'm4a' : type.includes('ogg') ? 'ogg' : 'webm'
      emit('done', new File(chunks, `voice.${ext}`, { type }), elapsed.value)
    }
    recorder.start(1000)
    startedAt = Date.now()
    ready.value = true
    ticker = setInterval(() => {
      elapsed.value = Date.now() - startedAt
      if (elapsed.value >= MAX_VOICE_MS) finish()
    }, 200)
  } catch (err) {
    release()
    if (!gone) emit('error', (err as Error).name === 'NotAllowedError' ? 'mic_denied' : 'mic_unavailable')
  }
})

function finish() {
  if (recorder?.state !== 'recording') return
  elapsed.value = Date.now() - startedAt
  result = 'send'
  recorder.stop()
}

onUnmounted(() => {
  gone = true
  if (recorder?.state === 'recording') recorder.stop()
  release()
})
</script>

<template>
  <div class="flex flex-1 items-center gap-3">
    <button
      type="button" class="flex size-10 shrink-0 items-center justify-center rounded-full text-destructive hover:bg-destructive/10"
      :aria-label="t('whatsapp.recordCancel')" @click="emit('cancel')"
    >
      <IconTrash class="size-5" />
    </button>
    <div class="flex flex-1 items-center gap-2 text-sm" role="status">
      <span class="size-2.5 rounded-full bg-red-500" :class="ready && 'animate-pulse'" />
      <span class="tabular-nums">{{ formatDuration(elapsed) }}</span>
      <span class="text-muted-foreground">{{ ready ? t('whatsapp.recording') : t('whatsapp.recordStarting') }}</span>
    </div>
    <button
      type="button" :disabled="!ready"
      class="flex size-10 shrink-0 items-center justify-center rounded-full bg-emerald-600 text-white hover:bg-emerald-700 disabled:opacity-50"
      :aria-label="t('whatsapp.send')" @click="finish"
    >
      <IconSend class="size-5" />
    </button>
  </div>
</template>
