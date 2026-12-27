<script setup lang="ts">
import { IconFile, IconMicrophone, IconPaperclip, IconSend, IconX } from '@tabler/icons-vue'
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from 'vue'
import { formatBytes, MAX_CAPTION, MAX_TEXT, MAX_UPLOAD_BYTES, mediaKind } from '~/lib/whatsapp'
import VoiceRecorder from './VoiceRecorder.vue'

const props = defineProps<{ conversationId: string, replyLabel: string | null, replyPreview: string | null, newestId: string | null, recipient?: string }>()
const emit = defineEmits<{
  text: [text: string, seenId: string | null]
  files: [files: File[], caption: string, seenId: string | null]
  voice: [file: File, durationMs: number, seenId: string | null]
  /** Somebody is writing, choosing files or recording. */
  typing: [active: boolean]
  cancelReply: []
}>()
const { t } = useI18n()

const text = ref('')
const files = ref<{ file: File, preview: string | null }[]>([])
const recording = ref(false)
const problem = ref('')
const input = ref<HTMLTextAreaElement | null>(null)
const picker = ref<HTMLInputElement | null>(null)

const max = computed(() => (files.value.length ? MAX_CAPTION : MAX_TEXT))
const tooLong = computed(() => text.value.trim().length > max.value)
const canSend = computed(() => !tooLong.value && (files.value.length > 0 || text.value.trim() !== ''))

// ── What was on screen when this message was begun ─────────────────────────
// Lets the server notice that a colleague replied while it was being written.
const seenId = ref<string | null>(null)
const begun = computed(() => text.value.trim() !== '' || files.value.length > 0 || recording.value)
watch([begun, () => props.newestId], () => {
  if (!begun.value) seenId.value = null
  else seenId.value ??= props.newestId
  try {
    const k = `${key(props.conversationId)}-seen`
    if (seenId.value) sessionStorage.setItem(k, seenId.value)
    else sessionStorage.removeItem(k)
  } catch { /* private mode */ }
}, { flush: 'sync' })
watch([text, () => files.value.length], () => emit('typing', begun.value))
let recordingBeat: ReturnType<typeof setInterval> | undefined
watch(recording, (on) => {
  clearInterval(recordingBeat)
  emit('typing', on)
  if (on) recordingBeat = setInterval(() => emit('typing', true), 4_000)
})
onUnmounted(() => clearInterval(recordingBeat))

// ── Drafts: per chat, gone when the tab closes ──────────────────────────────
const key = (id: string) => `wa-draft-${id}`
function restore() {
  try {
    seenId.value = sessionStorage.getItem(`${key(props.conversationId)}-seen`)
    text.value = sessionStorage.getItem(key(props.conversationId)) ?? ''
  } catch { text.value = '' }
  nextTick(resize)
}
watch(text, (value) => {
  try {
    if (value) sessionStorage.setItem(key(props.conversationId), value)
    else sessionStorage.removeItem(key(props.conversationId))
  } catch { /* private mode */ }
  nextTick(resize)
})
onMounted(restore)

function resize() {
  const el = input.value
  if (!el) return
  el.style.height = 'auto'
  el.style.height = `${Math.min(el.scrollHeight, 160)}px`
}

// ── Attachments ─────────────────────────────────────────────────────────────
function add(list: Iterable<File>) {
  problem.value = ''
  for (const file of list) {
    if (file.size > MAX_UPLOAD_BYTES) problem.value = t('whatsapp.errors.file_too_large')
    else if (file.size > 0) {
      files.value.push({ file, preview: mediaKind(file.type) === 'image' ? URL.createObjectURL(file) : null })
    }
  }
  input.value?.focus()
}
function remove(i: number) {
  const [gone] = files.value.splice(i, 1)
  if (gone?.preview) URL.revokeObjectURL(gone.preview)
}
function picked(e: Event) {
  const el = e.target as HTMLInputElement
  add(el.files ?? [])
  el.value = ''
}
function paste(e: ClipboardEvent) {
  const list = [...(e.clipboardData?.files ?? [])]
  if (!list.length) return
  e.preventDefault()
  add(list)
}
onUnmounted(() => { for (const f of files.value) if (f.preview) URL.revokeObjectURL(f.preview) })

function send() {
  if (!canSend.value) return
  const value = text.value.trim()
  if (files.value.length) emit('files', files.value.map(f => f.file), value, seenId.value)
  else emit('text', value, seenId.value)
  while (files.value.length) remove(0)
  text.value = ''
  problem.value = ''
  input.value?.focus()
}

/** On a touch keyboard Enter is the only way to make a new line. */
function enter(e: KeyboardEvent) {
  if (e.isComposing || e.shiftKey || window.matchMedia('(pointer: coarse)').matches) return
  e.preventDefault()
  send()
}

function recorded(file: File, durationMs: number) {
  const seen = seenId.value
  recording.value = false
  if (durationMs >= 700) emit('voice', file, durationMs, seen)
}
function recordError(code: 'mic_denied' | 'mic_unavailable') {
  recording.value = false
  problem.value = t(`whatsapp.errors.${code}`)
}

/** Puts a held back message in again without losing what is there. */
function putBack(value: string) {
  text.value = [value, text.value].filter(Boolean).join('\n')
  input.value?.focus()
}

defineExpose({ add, putBack, focus: () => input.value?.focus() })
</script>

<template>
  <div class="border-t bg-background p-2 pb-[max(0.5rem,env(safe-area-inset-bottom))] md:pb-2">
    <div v-if="replyLabel" data-testid="reply-bar" class="mb-2 flex items-start gap-2 rounded-md border-l-4 border-emerald-600 bg-muted px-3 py-1.5 text-sm">
      <div class="min-w-0 flex-1">
        <p class="text-xs font-medium text-emerald-700 dark:text-emerald-400">{{ replyLabel }}</p>
        <p class="truncate text-muted-foreground">{{ replyPreview }}</p>
      </div>
      <button type="button" class="p-1 text-muted-foreground" :aria-label="t('whatsapp.cancelReply')" @click="emit('cancelReply')">
        <IconX class="size-4" />
      </button>
    </div>

    <div v-if="files.length" class="mb-2 flex gap-2 overflow-x-auto">
      <div v-for="(f, i) in files" :key="i" class="relative flex h-20 w-28 shrink-0 flex-col items-center justify-center overflow-hidden rounded-md border bg-muted text-xs">
        <img v-if="f.preview" :src="f.preview" alt="" class="size-full object-cover">
        <template v-else>
          <IconFile class="size-6 text-muted-foreground" />
          <span class="w-full truncate px-1 text-center">{{ f.file.name }}</span>
          <span class="text-muted-foreground">{{ formatBytes(f.file.size) }}</span>
        </template>
        <button type="button" class="absolute right-1 top-1 rounded-full bg-black/60 p-1 text-white" :aria-label="t('common.remove')" @click="remove(i)">
          <IconX class="size-3" />
        </button>
      </div>
    </div>

    <p v-if="problem" class="mb-2 text-sm text-destructive" role="alert">{{ problem }}</p>
    <p v-else-if="tooLong" class="mb-2 text-sm text-destructive" role="alert">{{ t('whatsapp.errors.text_too_long', { max }) }}</p>

    <div class="flex items-end gap-1">
      <VoiceRecorder v-if="recording" @done="recorded" @cancel="recording = false" @error="recordError" />
      <template v-else>
        <button
          type="button" class="flex size-10 shrink-0 items-center justify-center rounded-full text-muted-foreground hover:bg-muted"
          :aria-label="t('whatsapp.attach')" @click="picker?.click()"
        >
          <IconPaperclip class="size-5" />
        </button>
        <input ref="picker" type="file" multiple class="hidden" @change="picked">
        <textarea
          ref="input" v-model="text" rows="1"
          class="max-h-40 min-h-10 flex-1 resize-none rounded-2xl border border-input bg-background px-4 py-2 text-base focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring md:text-sm"
          :placeholder="files.length ? t('whatsapp.captionPlaceholder') : recipient ? t('whatsapp.placeholderTo', { name: recipient }) : t('whatsapp.placeholder')"
          :aria-label="t('whatsapp.placeholder')"
          @keydown.enter="enter" @paste="paste"
        />
        <button
          v-if="canSend || text.trim()" type="button" :disabled="!canSend"
          class="flex size-10 shrink-0 items-center justify-center rounded-full bg-emerald-600 text-white hover:bg-emerald-700 disabled:opacity-50"
          :aria-label="t('whatsapp.send')" @click="send"
        >
          <IconSend class="size-5" />
        </button>
        <button
          v-else type="button" class="flex size-10 shrink-0 items-center justify-center rounded-full bg-emerald-600 text-white hover:bg-emerald-700"
          :aria-label="t('whatsapp.record')" @click="problem = ''; recording = true"
        >
          <IconMicrophone class="size-5" />
        </button>
      </template>
    </div>
  </div>
</template>
