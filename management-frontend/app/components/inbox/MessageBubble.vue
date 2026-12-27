<script setup lang="ts">
import {
  IconAlertCircle, IconArrowBackUp, IconCheck, IconChecks, IconClock, IconCopy, IconDownload, IconFile, IconHelpCircle, IconInfoCircle,
  IconLoader2, IconMapPin, IconMoodSmile, IconPencil, IconPlayerPlayFilled, IconPlus, IconUser,
} from '@tabler/icons-vue'
import { computed, nextTick, ref, watch } from 'vue'
import {
  MORE_REACTIONS, QUICK_REACTION, QUICK_REACTIONS, canRetry, deliveryState, formatBytes, formatDuration, linkParts, messageContacts, messageLocation, playablePath,
} from '~/lib/whatsapp'
import type { ChatMessage } from '~/composables/useWhatsAppChat'
import VoicePlayer from './VoicePlayer.vue'

const props = defineProps<{
  message: ChatMessage
  /** undefined = no quote, null = quoted message not available. */
  quoted: { name: string, preview: string } | null | undefined
  sender: string | null
  windowOpen: boolean
  selected: boolean
  fileUrl: (path: string, downloadAs?: string) => Promise<string | null>
}>()
const emit = defineEmits<{
  select: [], reply: [], react: [emoji: string], retry: [], discard: [], retryMedia: [], openImage: [url: string], jump: [], sized: [], info: [], draw: []
}>()
const { t, te, locale } = useI18n()

const m = computed(() => props.message)
const own = computed(() => m.value.direction === 'out')
const state = computed(() => (m.value.local === 'stuck' ? 'failed' : deliveryState(m.value.status)))
const text = computed(() => linkParts(m.value.body ?? ''))
const location = computed(() => (m.value.type === 'location' ? messageLocation(m.value.payload) : null))
const contacts = computed(() => (m.value.type === 'contacts' ? messageContacts(m.value.payload) : []))
const isVoice = computed(() => m.value.type === 'voice' || m.value.type === 'audio')
const hasFile = computed(() => !!(m.value.local_url || m.value.media_path))
const loadingMedia = computed(() => m.value.media_status === 'pending' && !own.value)
const problemOpen = ref(false)

// ── Reactions, the way WhatsApp, iMessage and Telegram do them ──────────────
const canReact = computed(() => props.windowOpen && !!m.value.wamid && !m.value.local)
const moreEmojis = ref(false)
const reactionsOpen = ref(false)
const hasReactions = computed(() => !!(m.value.reaction_in || m.value.reaction_out))
const menuEnd = ref<HTMLElement | null>(null)
// What opens under the bubble is scrolled into sight, also at the bottom of the chat.
const reveal = () => nextTick(() => menuEnd.value?.scrollIntoView?.({ block: 'nearest' }))
watch(() => props.selected, (on) => { if (!on) moreEmojis.value = false; else reveal() })
watch(moreEmojis, (on) => { if (on) reveal() })
watch(reactionsOpen, (on) => { if (on) reveal() })
function react(emoji: string) {
  moreEmojis.value = false
  reactionsOpen.value = false
  emit('react', m.value.reaction_out === emoji ? '' : emoji)
}
// Swipe to the right on a phone to reply, as in WhatsApp.
const SWIPE_TRIGGER = 64
const swipe = ref(0)
const swipeArmed = computed(() => swipe.value >= SWIPE_TRIGGER)
let start: { x: number, y: number, id: number } | null = null
let sideways = false
let swallowClick = false
function swipeStart(e: PointerEvent) {
  lastPointer = e.pointerType
  if (e.pointerType !== 'touch' || !canReact.value) return
  start = { x: e.clientX, y: e.clientY, id: e.pointerId }
  sideways = false
}
function swipeMove(e: PointerEvent) {
  if (!start || e.pointerId !== start.id) return
  const dx = e.clientX - start.x
  const dy = e.clientY - start.y
  if (!sideways) {
    if (Math.abs(dy) > 10) { start = null; return } // scrolling
    if (dx < 12) return
    sideways = true
  }
  const was = swipeArmed.value
  swipe.value = Math.min(100, dx < SWIPE_TRIGGER ? Math.max(0, dx) : SWIPE_TRIGGER + (dx - SWIPE_TRIGGER) * 0.3)
  if (swipeArmed.value && !was) navigator.vibrate?.(10)
}
function swipeEnd() {
  // The tap that ends a swipe opens nothing.
  if (sideways) { swallowClick = true; setTimeout(() => { swallowClick = false }, 400) }
  sideways = false
  if (swipeArmed.value) { lastTap = 0; emit('reply') }
  swipe.value = 0
  start = null
}
// A double tap on a phone gives a thumbs up (or takes it back), as in Telegram.
let lastPointer = ''
let lastTap = 0
function tap() {
  if (swallowClick) { swallowClick = false; return }
  const now = Date.now()
  if (lastPointer === 'touch' && canReact.value && now - lastTap < 300) {
    lastTap = 0
    if (props.selected) emit('select')
    react(QUICK_REACTION)
    return
  }
  lastTap = lastPointer === 'touch' ? now : 0
  emit('select')
}
const mayRetry = computed(() => m.value.local === 'stuck' || canRetry(m.value, props.windowOpen))

const errorText = computed(() => {
  const code = m.value.error_code === 131047 ? 'window_closed' : m.value.error_text ?? ''
  if (code && te(`whatsapp.errors.${code}`)) return t(`whatsapp.errors.${code}`)
  return t('whatsapp.failed')
})
/** Meta's own English wording, only as a detail. */
const errorDetail = computed(() =>
  m.value.error_text && !te(`whatsapp.errors.${m.value.error_text}`) ? m.value.error_text : undefined)

// ── Media ───────────────────────────────────────────────────────────────────
const preview = ref<string | null>(null)
const previewFailed = ref(false)
const video = ref<string | null>(null)
const source = async () => m.value.local_url ?? (playablePath(m.value) ? await props.fileUrl(playablePath(m.value)!) : null)

watch(() => [m.value.thumb_path, m.value.media_path, m.value.local_url], async () => {
  previewFailed.value = false
  if (m.value.type === 'video') preview.value = m.value.thumb_path ? await props.fileUrl(m.value.thumb_path) : null
  else if (m.value.type === 'image' || m.value.type === 'sticker') {
    const path = m.value.thumb_path ?? m.value.media_path
    // Keep showing the own picture until the uploaded one is there.
    const next = m.value.local_url ?? (path ? await props.fileUrl(path) : null)
    if (next) preview.value = next
  }
}, { immediate: true })

async function openImage() {
  // The tap that ends a swipe over the picture opens nothing either.
  if (swallowClick) { swallowClick = false; return }
  const url = m.value.local_url ?? (m.value.media_path ? await props.fileUrl(m.value.media_path) : null)
  if (url) emit('openImage', url)
}
async function playVideo() {
  video.value = await source()
}
async function download() {
  if (!m.value.media_path) return
  const url = await props.fileUrl(m.value.media_path, m.value.file_name || 'file')
  if (!url) return
  const a = document.createElement('a')
  a.href = url
  a.rel = 'noopener'
  a.click()
}
const copy = () => navigator.clipboard?.writeText(m.value.body ?? '')
const canCopy = computed(() => !!m.value.body && typeof navigator !== 'undefined' && !!navigator.clipboard)
</script>

<template>
  <div class="flex flex-col" :class="own ? 'items-end' : 'items-start'">
    <div class="relative flex w-full" :class="own ? 'justify-end' : 'justify-start'">
    <span
      v-if="swipe > 0" aria-hidden="true"
      class="absolute left-2 top-1/2 flex size-8 items-center justify-center rounded-full transition-colors"
      :class="swipeArmed ? 'bg-emerald-600 text-white' : 'bg-muted text-muted-foreground'"
      :style="{ opacity: Math.min(1, swipe / 30), transform: `translateY(-50%) scale(${swipeArmed ? 1.1 : Math.min(1, swipe / SWIPE_TRIGGER)})` }"
    ><IconArrowBackUp class="size-4" /></span>
    <div
      class="group/bubble flex max-w-[85%] items-center gap-1 md:max-w-[70%]" :class="[own && 'flex-row-reverse', !swipe && 'transition-transform']"
      :style="swipe ? { transform: `translateX(${swipe}px)` } : undefined"
    >
    <div
      class="relative min-w-0 rounded-2xl px-3 py-2 text-sm shadow-sm"
      :class="own ? 'rounded-br-sm bg-emerald-100 dark:bg-emerald-900/60' : 'rounded-bl-sm border bg-card'"
      data-testid="bubble" style="touch-action: pan-y"
      @pointerdown="swipeStart" @pointermove="swipeMove" @pointerup="swipeEnd" @pointercancel="swipeEnd" @click="tap"
    >
      <p v-if="sender" class="mb-0.5 text-xs font-medium text-emerald-700 dark:text-emerald-300">{{ sender }}</p>

      <button
        v-if="quoted !== undefined" type="button"
        class="mb-1.5 block w-full rounded-md border-l-4 border-emerald-600 bg-foreground/5 px-2 py-1 text-left"
        @click.stop="emit('jump')"
      >
        <span v-if="quoted" class="block text-xs font-medium">{{ quoted.name }}</span>
        <span class="line-clamp-2 text-xs text-muted-foreground">{{ quoted?.preview ?? t('whatsapp.quotedMissing') }}</span>
      </button>

      <!-- Media not here (yet) -->
      <div v-if="loadingMedia" class="flex items-center gap-2 py-2 text-muted-foreground">
        <IconLoader2 class="size-4 animate-spin" /> {{ t('whatsapp.mediaLoading') }}
      </div>
      <div v-else-if="m.media_status === 'failed' && !own" class="flex flex-wrap items-center gap-2 py-1 text-muted-foreground">
        <IconAlertCircle class="size-4" /> {{ t('whatsapp.mediaFailed') }}
        <button type="button" class="font-medium text-foreground underline" @click.stop="emit('retryMedia')">{{ t('whatsapp.loadAgain') }}</button>
      </div>

      <VoicePlayer v-else-if="isVoice && hasFile" :duration-ms="m.duration_ms" :source="source" @click.stop />

      <template v-else-if="m.type === 'image' || m.type === 'sticker'">
        <button v-if="preview && !previewFailed" type="button" class="block" :aria-label="t('whatsapp.openImage')" @click.stop="openImage">
          <img
            :src="preview" alt="" draggable="false" class="rounded-lg object-contain"
            :class="m.type === 'sticker' ? 'size-32' : 'max-h-80 min-h-24 max-w-full'"
            @load="emit('sized')" @error="previewFailed = true"
          >
        </button>
        <button v-else-if="hasFile" type="button" class="flex items-center gap-2 py-1 underline" @click.stop="download">
          <IconDownload class="size-4" /> {{ t('whatsapp.types.image') }}
        </button>
      </template>

      <template v-else-if="m.type === 'video' && hasFile">
        <video v-if="video" :src="video" controls autoplay playsinline class="max-h-96 w-80 max-w-full rounded-lg bg-black" @click.stop />
        <button
          v-else type="button" :aria-label="t('whatsapp.play')"
          class="relative flex h-44 w-72 max-w-full items-center justify-center overflow-hidden rounded-lg bg-black"
          @click.stop="playVideo"
        >
          <img v-if="preview" :src="preview" alt="" class="absolute inset-0 size-full object-contain">
          <span class="relative flex size-12 items-center justify-center rounded-full bg-black/60 text-white"><IconPlayerPlayFilled class="size-6" /></span>
          <span v-if="m.duration_ms" class="absolute bottom-1.5 right-2 rounded bg-black/60 px-1.5 text-xs text-white">{{ formatDuration(m.duration_ms) }}</span>
        </button>
      </template>

      <button v-else-if="m.type === 'document' && hasFile" type="button" class="flex w-64 max-w-full items-center gap-3 rounded-lg bg-foreground/5 p-2 text-left" @click.stop="download">
        <IconFile class="size-7 shrink-0 text-muted-foreground" />
        <span class="min-w-0 flex-1">
          <span class="block truncate font-medium">{{ m.file_name || t('whatsapp.types.document') }}</span>
          <span class="text-xs text-muted-foreground">{{ formatBytes(m.file_size, t('whatsapp.decimal')) }}</span>
        </span>
        <IconDownload class="size-4 shrink-0" />
      </button>

      <a
        v-if="location" :href="`https://www.google.com/maps/search/?api=1&query=${location.latitude},${location.longitude}`"
        target="_blank" rel="noopener noreferrer" class="flex items-start gap-2 underline" @click.stop
      >
        <IconMapPin class="mt-0.5 size-4 shrink-0" />
        <span>{{ location.name || t('whatsapp.types.location') }}<span v-if="location.address" class="block text-xs text-muted-foreground">{{ location.address }}</span></span>
      </a>

      <div v-for="(c, i) in contacts" :key="i" class="flex items-start gap-2">
        <IconUser class="mt-0.5 size-4 shrink-0" />
        <div>
          <p class="font-medium">{{ c.name }}</p>
          <a v-for="p in c.phones" :key="p" :href="`tel:${p.replace(/[^\d+]/g, '')}`" class="block underline" @click.stop>{{ p }}</a>
        </div>
      </div>

      <p v-if="m.type === 'unsupported'" class="italic text-muted-foreground">{{ t('whatsapp.unsupported') }}</p>
      <p v-if="m.type === 'template'" class="text-[11px] font-medium uppercase tracking-wide text-muted-foreground">{{ t('whatsapp.types.template') }}</p>

      <p v-if="m.body && !location && !contacts.length" class="whitespace-pre-wrap [overflow-wrap:anywhere]" :class="m.type !== 'text' && m.type !== 'template' && 'mt-1.5'">
        <template v-for="(part, i) in text" :key="i"><a
          v-if="part.href" :href="part.href" target="_blank" rel="noopener noreferrer nofollow" class="text-blue-600 underline dark:text-blue-400" @click.stop
        >{{ part.text }}</a><template v-else>{{ part.text }}</template></template>
      </p>

      <p class="mt-0.5 flex items-center justify-end gap-1 text-[11px] text-muted-foreground">
        {{ new Date(m.wa_timestamp).toLocaleTimeString(locale, { hour: '2-digit', minute: '2-digit' }) }}
        <span v-if="state !== 'none'" :title="t(`whatsapp.state.${state}`)">
          <IconClock v-if="state === 'waiting'" class="size-3.5" />
          <IconCheck v-else-if="state === 'sent'" class="size-3.5" />
          <IconChecks v-else-if="state === 'delivered'" class="size-3.5" />
          <IconChecks v-else-if="state === 'read'" class="size-3.5 text-sky-500" />
          <IconHelpCircle v-else-if="state === 'unknown'" class="size-3.5 text-amber-600" />
          <IconAlertCircle v-else class="size-3.5 text-destructive" />
          <span class="sr-only">{{ t(`whatsapp.state.${state}`) }}</span>
        </span>
      </p>

      <!-- Who reacted opens on tap; the own one can be taken back there. -->
      <button
        v-if="hasReactions" :key="`${m.reaction_in}${m.reaction_out}`" type="button"
        class="reaction-pop absolute -bottom-3.5 flex items-center gap-0.5 rounded-full border bg-background px-1.5 py-px text-sm shadow-sm hover:bg-muted"
        :class="own ? 'right-2' : 'left-2'" :aria-label="t('whatsapp.reactions')" data-testid="reaction-chip"
        @click.stop="reactionsOpen = !reactionsOpen"
      >
        <span v-if="m.reaction_in">{{ m.reaction_in }}</span><span v-if="m.reaction_out">{{ m.reaction_out }}</span>
        <span v-if="m.reaction_in && m.reaction_out" class="ml-0.5 text-[11px] text-muted-foreground">2</span>
      </button>
    </div>
    <!-- On a computer a smiley next to the bubble, as in WhatsApp Web. -->
    <button
      v-if="canReact && !selected" type="button"
      class="hidden size-7 shrink-0 items-center justify-center rounded-full text-muted-foreground opacity-0 transition-opacity hover:bg-muted hover:text-foreground focus-visible:opacity-100 group-hover/bubble:opacity-100 md:flex"
      :aria-label="t('whatsapp.addReaction')" :title="t('whatsapp.addReaction')" data-testid="react-hover" @click.stop="emit('select')"
    >
      <IconMoodSmile class="size-5" />
    </button>
    </div>
    </div>

    <div v-if="hasReactions" class="h-3.5" />

    <div v-if="reactionsOpen && hasReactions" class="mt-1 w-64 max-w-[85%] rounded-xl border bg-popover p-1 text-sm shadow-md" data-testid="reaction-list">
      <p class="px-2 py-1 text-xs font-medium text-muted-foreground">{{ t('whatsapp.reactions') }}</p>
      <div v-if="m.reaction_in" class="flex items-center gap-3 rounded-lg px-2 py-1.5">
        <span class="text-xl">{{ m.reaction_in }}</span><span>{{ t('whatsapp.reactionCustomer') }}</span>
      </div>
      <button
        v-if="m.reaction_out" type="button" class="flex w-full items-center gap-3 rounded-lg px-2 py-1.5 text-left enabled:hover:bg-muted"
        :disabled="!canReact" @click="react(m.reaction_out)"
      >
        <span class="text-xl">{{ m.reaction_out }}</span>
        <span class="flex flex-col"><span>{{ t('whatsapp.reactionTeam') }}</span>
          <span v-if="canReact" class="text-xs text-muted-foreground">{{ t('whatsapp.tapToRemove') }}</span></span>
      </button>
    </div>

    <!-- One short line like in the apps; the reason and what can be done open on tap. -->
    <div v-if="state === 'failed' || state === 'unknown'" class="mt-1 flex max-w-[85%] flex-col text-xs" :class="own ? 'items-end' : 'items-start'" role="alert">
      <button
        type="button" class="inline-flex items-center gap-1 rounded-md px-1.5 py-1 hover:bg-muted"
        :class="state === 'failed' ? 'text-destructive' : 'text-amber-700 dark:text-amber-400'" :aria-expanded="problemOpen"
        data-testid="problem-line" @click.stop="problemOpen = !problemOpen"
      >
        <component :is="state === 'failed' ? IconAlertCircle : IconHelpCircle" class="size-3.5 shrink-0" />
        <span class="font-semibold">{{ state === 'failed' ? t('whatsapp.failedShort') : t('whatsapp.unknownShort') }}</span>
        <span>· {{ t('whatsapp.tapForOptions') }}</span>
      </button>
      <div v-if="problemOpen" class="mt-1 max-w-80 rounded-lg border bg-popover p-3 text-left shadow-md">
        <p :class="state === 'failed' ? 'text-destructive' : 'text-amber-700 dark:text-amber-400'" :title="errorDetail">
          {{ state === 'failed' ? errorText : t('whatsapp.unknown') }}
        </p>
        <div class="mt-2 flex flex-wrap gap-2">
          <button v-if="mayRetry" type="button" class="h-8 rounded-md bg-emerald-600 px-3 font-medium text-white hover:bg-emerald-700" @click="problemOpen = false; emit('retry')">{{ t('whatsapp.sendAgain') }}</button>
          <button v-if="m.local === 'stuck'" type="button" class="h-8 rounded-md border px-3 hover:bg-muted" @click="problemOpen = false; emit('discard')">{{ t('common.delete') }}</button>
          <button type="button" class="h-8 rounded-md px-3 text-muted-foreground hover:bg-muted" @click="problemOpen = false">{{ t('common.cancel') }}</button>
        </div>
      </div>
    </div>

    <template v-if="selected && !m.local">
      <!-- The reaction bar on its own, the actions under it. -->
      <div v-if="canReact" class="mt-1.5 flex items-center gap-0.5 rounded-full border bg-popover p-1 shadow-lg" data-testid="reaction-bar">
        <button
          v-for="e in QUICK_REACTIONS" :key="e" type="button"
          class="flex size-10 items-center justify-center rounded-full text-2xl transition-transform hover:scale-125 hover:bg-muted active:scale-95"
          :class="m.reaction_out === e && 'bg-emerald-100 dark:bg-emerald-900/60'" :aria-label="t('whatsapp.react', { emoji: e })" :aria-pressed="m.reaction_out === e"
          @click.stop="react(e)"
        >{{ e }}</button>
        <button
          type="button" class="flex size-10 items-center justify-center rounded-full bg-muted text-muted-foreground hover:text-foreground"
          :aria-label="t('whatsapp.moreReactions')" :aria-expanded="moreEmojis" @click.stop="moreEmojis = !moreEmojis"
        >
          <IconPlus class="size-5" />
        </button>
      </div>
      <div v-if="canReact && moreEmojis" class="mt-1 grid max-w-full grid-cols-6 gap-0.5 rounded-2xl border bg-popover p-1.5 shadow-lg" data-testid="more-reactions">
        <button
          v-for="e in MORE_REACTIONS" :key="e" type="button"
          class="flex size-9 items-center justify-center rounded-full text-xl hover:bg-muted" :class="m.reaction_out === e && 'bg-emerald-100 dark:bg-emerald-900/60'"
          :aria-label="t('whatsapp.react', { emoji: e })" @click.stop="react(e)"
        >{{ e }}</button>
      </div>
      <div class="mt-1 flex flex-wrap items-center gap-1 rounded-full border bg-popover px-2 py-1 shadow-md">
        <button v-if="canReact" type="button" class="flex h-9 items-center gap-1.5 rounded-full px-2.5 hover:bg-muted" @click="emit('reply')">
          <IconArrowBackUp class="size-5" /><span class="text-xs">{{ t('whatsapp.reply') }}</span>
        </button>
        <button
          v-if="canReact && m.type === 'image' && hasFile" type="button" class="flex size-9 items-center justify-center rounded-full hover:bg-muted"
          :aria-label="t('whatsapp.markup.title')" :title="t('whatsapp.markup.title')" data-testid="draw" @click="emit('draw'); emit('select')"
        >
          <IconPencil class="size-5" />
        </button>
        <button v-if="canCopy" type="button" class="flex size-9 items-center justify-center rounded-full hover:bg-muted" :aria-label="t('whatsapp.copy')" :title="t('whatsapp.copy')" @click="copy(); emit('select')">
          <IconCopy class="size-5" />
        </button>
        <button v-if="m.media_path" type="button" class="flex size-9 items-center justify-center rounded-full hover:bg-muted" :aria-label="t('whatsapp.download')" :title="t('whatsapp.download')" @click="download">
          <IconDownload class="size-5" />
        </button>
        <button type="button" class="flex size-9 items-center justify-center rounded-full hover:bg-muted" :aria-label="t('whatsapp.info.title')" :title="t('whatsapp.info.title')" @click="emit('info'); emit('select')">
          <IconInfoCircle class="size-5" />
        </button>
      </div>
    </template>
    <div ref="menuEnd" aria-hidden="true" />
  </div>
</template>

<style scoped>
.reaction-pop { animation: reaction-pop 0.25s ease-out; }
@keyframes reaction-pop {
  0% { transform: scale(0.4); }
  70% { transform: scale(1.15); }
  100% { transform: scale(1); }
}
@media (prefers-reduced-motion: reduce) { .reaction-pop { animation: none; } }
</style>
