<script lang="ts">
/** Starting one recording pauses the other. */
let playing: HTMLAudioElement | null = null
</script>

<script setup lang="ts">
import { IconPlayerPauseFilled, IconPlayerPlayFilled, IconLoader2 } from '@tabler/icons-vue'
import { computed, onUnmounted, ref } from 'vue'
import { formatDuration } from '~/lib/whatsapp'

const props = defineProps<{
  durationMs: number | null
  /** Resolved on the first tap, so opening a chat does not fetch every recording. */
  source: () => Promise<string | null>
}>()

const { t } = useI18n()
const SPEEDS = [1, 1.5, 2]

const audio = ref<HTMLAudioElement | null>(null)
const isPlaying = ref(false)
const busy = ref(false)
const error = ref(false)
const position = ref(0)
const speed = ref(1)
const measured = ref<number | null>(null)
const total = computed(() => props.durationMs ?? measured.value ?? 0)

async function toggle() {
  const el = audio.value!
  if (isPlaying.value) return el.pause()
  busy.value = true
  error.value = false
  try {
    // A signed URL lives for an hour; a paused player may be older than that.
    if (!el.src || el.error) {
      const at = position.value
      const url = await props.source()
      if (!url) throw new Error('no url')
      el.src = url
      if (at > 0) el.currentTime = at / 1000
    }
    if (playing && playing !== el) playing.pause()
    playing = el
    el.playbackRate = speed.value
    await el.play()
  } catch (err) {
    if ((err as Error).name !== 'AbortError') error.value = true
  } finally {
    busy.value = false
  }
}

function seek(e: Event) {
  position.value = Number((e.target as HTMLInputElement).value)
  if (audio.value?.src) audio.value.currentTime = position.value / 1000
}

function nextSpeed() {
  speed.value = SPEEDS[(SPEEDS.indexOf(speed.value) + 1) % SPEEDS.length]!
  if (audio.value) audio.value.playbackRate = speed.value
}

function ended() {
  isPlaying.value = false
  position.value = 0
}

onUnmounted(() => {
  audio.value?.pause()
  if (playing === audio.value) playing = null
})
</script>

<template>
  <div class="w-64 max-w-full">
    <div class="flex items-center gap-2">
      <button
        type="button"
        class="flex size-10 shrink-0 items-center justify-center rounded-full bg-emerald-600 text-white transition-colors hover:bg-emerald-700"
        :aria-label="isPlaying ? t('whatsapp.pause') : t('whatsapp.play')"
        @click="toggle"
      >
        <IconLoader2 v-if="busy" class="size-5 animate-spin" />
        <IconPlayerPauseFilled v-else-if="isPlaying" class="size-5" />
        <IconPlayerPlayFilled v-else class="size-5" />
      </button>
      <input
        type="range" min="0" :max="Math.max(total, 1)" step="100" :value="position"
        class="h-6 min-w-0 flex-1 accent-emerald-600"
        :aria-label="t('whatsapp.seek')"
        @input="seek"
      >
      <button
        type="button"
        class="w-9 shrink-0 rounded-full bg-foreground/10 py-1 text-xs font-medium tabular-nums"
        :aria-label="t('whatsapp.speed')"
        @click="nextSpeed"
      >
        {{ speed }}×
      </button>
    </div>
    <p class="pl-12 text-xs tabular-nums text-muted-foreground">
      <span v-if="error" class="text-destructive">{{ t('whatsapp.playFailed') }}</span>
      <template v-else>{{ position > 0 ? `${formatDuration(position)} / ` : '' }}{{ formatDuration(total) }}</template>
    </p>
    <audio
      ref="audio" preload="none"
      @play="isPlaying = true" @pause="isPlaying = false" @ended="ended" @error="error = !!audio?.src"
      @timeupdate="position = (audio?.currentTime ?? 0) * 1000"
      @loadedmetadata="measured = Number.isFinite(audio?.duration) ? audio!.duration * 1000 : null"
    />
  </div>
</template>
