<script setup lang="ts">
import { IconArrowDown, IconArrowLeft, IconBuildingStore, IconCheck, IconChevronDown, IconClock, IconDots, IconEye, IconLoader2, IconMail, IconPencil, IconPhone, IconRotate, IconX } from '@tabler/icons-vue'
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from '@/components/ui/dropdown-menu'
import { avatarClass, initials } from '~/lib/inbox'
import { computed, nextTick, onMounted, onUnmounted, ref, toRef, watch } from 'vue'
import { activeColleagues, conversationName, firstName, windowLeftMs, windowNotice, type Presence, type WhatsAppConversation, type WhatsAppTemplate } from '~/lib/whatsapp'
import type { ChatMessage } from '~/composables/useWhatsAppChat'
import { WhatsAppError } from '~/composables/useWhatsAppInbox'
import MessageBubble from './MessageBubble.vue'
import MessageComposer from './MessageComposer.vue'
import MarkupEditor from './MarkupEditor.vue'
import MessageInfoDialog from './MessageInfoDialog.vue'
import TemplateDialog from './TemplateDialog.vue'

const props = defineProps<{
  conversation: WhatsAppConversation
  channelEnabled: boolean
  machines: { id: string, name: string }[]
  presence: Presence[]
  presenceNow: number
}>()
const emit = defineEmits<{
  back: []
  typing: [active: boolean]
  update: [patch: Partial<Pick<WhatsAppConversation, 'status' | 'machine_id' | 'custom_name' | 'marked_unread'>>]
}>()
const { t, te, locale } = useI18n()
const user = useSupabaseUser() as any

const id = toRef(() => props.conversation.id)
const chat = useWhatsAppChat(id)
const { messages, names, held, newestId, loading, loadingOlder, hasOlder, failed } = chat

const name = computed(() => conversationName(props.conversation))
const phone = computed(() => (props.conversation.wa_id ? `+${props.conversation.wa_id}` : null))
const problem = ref('')

// ── Colleagues ──────────────────────────────────────────────────────────────
const active = computed(() => activeColleagues(props.presence, props.conversation.id, me.value ?? null, props.presenceNow))
const firstNames = (state: 'typing' | 'viewing') => active.value.filter(p => p.state === state).map(p => p.name.split(' ')[0] || p.name)
/** Typing shows as a bubble at the end of the history, reading along as a line above the field. */
const typing = computed(() => firstNames('typing'))
const readers = computed(() => firstNames('viewing'))
const fasterReply = computed(() => {
  if (!held.value.length) return null
  const m = messages.value.filter(x => x.direction === 'out' && !x.local && x.sent_by !== me.value && x.status !== 'failed').at(-1)
  return { name: (m?.sent_by && names.get(m.sent_by)) || t('whatsapp.colleague'), text: m ? describe(m) : '' }
})
const sendHeld = () => { for (const m of held.value) chat.retry(m) }
const keepHeld = () => { composer.value?.putBack(chat.takeBack()) }

// ── 24-hour window ──────────────────────────────────────────────────────────
const now = ref(Date.now())
const clock = setInterval(() => { now.value = Date.now() }, 30_000)
const left = computed(() => windowLeftMs(props.conversation.last_inbound_at, now.value))
const notice = computed(() => windowNotice(left.value))
const timeLeft = computed(() => {
  const minutes = Math.ceil(left.value / 60_000)
  return t('whatsapp.timeLeft', { h: Math.floor(minutes / 60), m: minutes % 60 })
})
/** "23:41" today, "Sa., 27.12., 09:12" on another day. */
function exactTime(ms: number): string {
  const d = new Date(ms)
  const time = d.toLocaleTimeString(locale.value, { hour: '2-digit', minute: '2-digit' })
  if (d.toDateString() === new Date(now.value).toDateString()) return time
  return `${d.toLocaleDateString(locale.value, { weekday: 'short', day: 'numeric', month: 'numeric' })}, ${time}`
}
const lastInbound = computed(() => Date.parse(props.conversation.last_inbound_at ?? '') || 0)
const closesAt = computed(() => exactTime(lastInbound.value + 24 * 60 * 60 * 1000))
const lastWrote = computed(() => (lastInbound.value ? exactTime(lastInbound.value) : null))
const machineName = computed(() => props.machines.find(x => x.id === props.conversation.machine_id)?.name ?? null)

// ── Rows ────────────────────────────────────────────────────────────────────
const day = (iso: string) => new Date(iso).toDateString()
function dayLabel(iso: string): string {
  const today = new Date(now.value)
  const yesterday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1)
  if (day(iso) === today.toDateString()) return t('whatsapp.today')
  if (day(iso) === yesterday.toDateString()) return t('whatsapp.yesterday')
  return new Date(iso).toLocaleDateString(locale.value, { weekday: 'short', day: 'numeric', month: 'long', year: 'numeric' })
}
const describe = (m: ChatMessage) => m.body || (m.type === 'text' ? '' : t(`whatsapp.types.${m.type}`))
const author = (m: ChatMessage) => (m.direction === 'in' ? name.value : (m.sent_by && names.get(m.sent_by)) || t('whatsapp.us'))
const me = computed(() => user.value?.id ?? user.value?.sub)

// "2 new messages": how many were unread when the chat opened, above the oldest of them.
const unreadAtOpen = ref(props.conversation.unread_count)
const firstUnreadKey = ref<string | null>(null)
watch(() => props.conversation.id, () => { unreadAtOpen.value = props.conversation.unread_count; firstUnreadKey.value = null })
watch([messages, unreadAtOpen], () => {
  const count = unreadAtOpen.value
  if (!count || firstUnreadKey.value) return
  const inbound = messages.value.filter(m => m.direction === 'in')
  const first = inbound.length >= count ? inbound[inbound.length - count] : undefined
  if (first) firstUnreadKey.value = first.client_id ?? first.id
}, { immediate: true })

const rows = computed(() => {
  const byWamid = new Map(messages.value.filter(m => m.wamid).map(m => [m.wamid!, m]))
  return messages.value.map((m, i) => {
    const before = messages.value[i - 1]
    const after = messages.value[i + 1]
    const target = m.reply_to_wamid ? byWamid.get(m.reply_to_wamid) : undefined
    return {
      m,
      // Survives the switch from the local copy to the server's row.
      key: m.client_id ?? m.id,
      day: !before || day(before.wa_timestamp) !== day(m.wa_timestamp) ? dayLabel(m.wa_timestamp) : null,
      quoted: !m.reply_to_wamid ? undefined : target ? { name: author(target), preview: describe(target) } : null,
      quotedKey: target ? target.client_id ?? target.id : null,
      // Who in the team wrote it, once per run of replies.
      sender: m.direction === 'out' && m.sent_by && (before?.direction !== 'out' || before.sent_by !== m.sent_by)
        ? names.get(m.sent_by) || (m.sent_by === me.value ? t('whatsapp.you') : null) : null,
      // Messages in a row from the same side sit closer together.
      tight: !!after && after.direction === m.direction && after.sent_by === m.sent_by
        && day(after.wa_timestamp) === day(m.wa_timestamp),
    }
  })
})

// ── Scrolling ───────────────────────────────────────────────────────────────
const scroller = ref<HTMLElement | null>(null)
const atBottom = ref(true)
const missed = ref(false)

function toBottom() {
  const el = scroller.value
  if (el) el.scrollTop = el.scrollHeight
  atBottom.value = true
  missed.value = false
}
async function scrolled() {
  const el = scroller.value!
  atBottom.value = el.scrollHeight - el.scrollTop - el.clientHeight < 80
  if (atBottom.value) missed.value = false
  if (el.scrollTop < 200 && hasOlder.value && !loadingOlder.value) {
    const { scrollHeight, scrollTop } = el
    await chat.loadOlder()
    await nextTick()
    // Safari has no scroll anchoring: keep the line being read in place.
    if (el.scrollTop === scrollTop) el.scrollTop = scrollTop + el.scrollHeight - scrollHeight
  }
}
watch(() => rows.value.at(-1)?.key, async () => {
  const last = messages.value.at(-1)
  const follow = atBottom.value || !!last?.local
  await nextTick()
  if (follow) toBottom()
  else missed.value = true
})
// The typing bubble must not appear below the visible end.
watch(() => typing.value.length > 0, async () => {
  if (!atBottom.value) return
  await nextTick()
  toBottom()
})
watch(id, () => {
  atBottom.value = true
  missed.value = false
  replyTo.value = null
  selected.value = null
  renaming.value = false
  problem.value = ''
})
function jump(key: string | null) {
  if (key) document.getElementById(`wa-${key}`)?.scrollIntoView({ block: 'center', behavior: 'smooth' })
}

// The on-screen keyboard does not change the layout height on iOS.
const viewport = ref<string | undefined>()
function fit() {
  const vv = window.visualViewport
  viewport.value = vv && window.innerWidth < 768 ? `${vv.height}px` : undefined
  if (atBottom.value) nextTick(toBottom)
}
// A notice above the composer or a growing text must not cover the last message.
let resized: ResizeObserver | undefined
onMounted(() => {
  resized = new ResizeObserver(() => { if (atBottom.value) toBottom() })
  resized.observe(scroller.value!)
  window.visualViewport?.addEventListener('resize', fit)
  fit()
})
onUnmounted(() => {
  window.visualViewport?.removeEventListener('resize', fit)
  resized?.disconnect()
  clearInterval(clock)
})

// ── Actions ─────────────────────────────────────────────────────────────────
const composer = ref<InstanceType<typeof MessageComposer> | null>(null)
const replyTo = ref<ChatMessage | null>(null)
const selected = ref<string | null>(null)
const image = ref<string | null>(null)
/** Whose picture is open, so one can draw on it to answer. */
const imageOf = ref<ChatMessage | null>(null)
/** Drawing on a picture to answer with it; the picture's address once loaded. */
const drawing = ref<{ m: ChatMessage, url: string } | null>(null)
const canDraw = (m: ChatMessage | null) => !!m && m.type === 'image' && !!m.wamid && !m.local && notice.value !== 'closed' && props.channelEnabled
const infoFor = ref<string | null>(null)
// Writing after the 24 h window: only an approved template, charged by Meta.
const templateOpen = ref(false)
const customerName = computed(() => props.conversation.custom_name || props.conversation.profile_name || null)
const sendTemplate = (x: WhatsAppTemplate, params: string[]) => chat.sendTemplate(x, params, newestId.value)
const renaming = ref(false)
const newName = ref('')
const dragging = ref(false)

async function attempt(action: () => Promise<unknown>) {
  problem.value = ''
  try {
    await action()
  } catch (err) {
    const code = (err as Error).message
    problem.value = te(`whatsapp.errors.${code}`) ? t(`whatsapp.errors.${code}`) : t('whatsapp.actionFailed')
  }
}
function sendText(text: string, seenId: string | null) {
  chat.sendText(text, replyTo.value, seenId)
  replyTo.value = null
}
function sendFiles(files: File[], caption: string, seenId: string | null) {
  files.forEach((f, i) => chat.sendFile(f, i === 0 ? caption : '', i === 0 ? replyTo.value : null, seenId))
  replyTo.value = null
}
function sendVoice(file: File, durationMs: number, seenId: string | null) {
  chat.sendVoice(file, durationMs, replyTo.value, seenId)
  replyTo.value = null
}
function retry(m: ChatMessage) {
  if (m.status === 'unknown' && !confirm(t('whatsapp.confirmResend'))) return
  attempt(async () => {
    try {
      await chat.retry(m)
    } catch (err) {
      const reply = err instanceof WhatsAppError && err.code === 'newer_reply' ? err.answer?.message : null
      if (!reply) throw err
      const name = names.get(reply.sent_by) || t('whatsapp.colleague')
      if (confirm(t('whatsapp.confirmResendReplied', { name, text: describe(reply) }))) await chat.retry(m, reply.id)
    }
  })
}
async function draw(m: ChatMessage) {
  const url = m.local_url ?? (m.media_path ? await chat.fileUrl(m.media_path) : null)
  if (url) drawing.value = { m, url }
}
/** The drawing goes out as a photo that quotes the picture it was drawn on. */
function sendDrawing(file: File, caption: string) {
  const m = drawing.value?.m
  if (!m) return
  chat.sendFile(file, caption, m, newestId.value)
  drawing.value = null
  replyTo.value = null
  nextTick(toBottom)
}
function reply(m: ChatMessage) {
  replyTo.value = m
  selected.value = null
  composer.value?.focus()
}
function react(m: ChatMessage, emoji: string) {
  selected.value = null
  attempt(() => chat.react(m, emoji))
}
function saveName() {
  renaming.value = false
  emit('update', { custom_name: newName.value.trim() || null })
}
function drop(e: DragEvent) {
  dragging.value = false
  if (e.dataTransfer?.files.length) composer.value?.add(e.dataTransfer.files)
}
</script>

<template>
  <section
    class="relative flex min-h-0 min-w-0 flex-col bg-background" :style="{ height: viewport }" :aria-label="name"
    @dragover.prevent="dragging = notice !== 'closed' && channelEnabled" @dragleave.self="dragging = false" @drop.prevent="drop"
  >
    <header class="flex items-center gap-2 border-b px-2 py-2 pt-[max(0.5rem,env(safe-area-inset-top))] md:px-4 md:pt-2">
      <button type="button" class="flex size-10 shrink-0 items-center justify-center rounded-full hover:bg-muted md:hidden" :aria-label="t('whatsapp.back')" @click="emit('back')">
        <IconArrowLeft class="size-5" />
      </button>
      <form v-if="renaming" class="flex min-w-0 flex-1 items-center gap-1" @submit.prevent="saveName">
        <input
          v-model="newName" autofocus maxlength="200" :placeholder="conversation.profile_name ?? ''" :aria-label="t('whatsapp.rename')"
          class="h-9 min-w-0 flex-1 rounded-md border border-input bg-background px-3 text-base md:text-sm" @keydown.esc="renaming = false"
        >
        <button type="submit" class="flex size-9 items-center justify-center rounded-full hover:bg-muted" :aria-label="t('common.save')"><IconCheck class="size-5" /></button>
        <button type="button" class="flex size-9 items-center justify-center rounded-full hover:bg-muted" :aria-label="t('common.cancel')" @click="renaming = false"><IconX class="size-5" /></button>
      </form>
      <template v-else>
        <span class="flex size-9 shrink-0 items-center justify-center rounded-full text-sm font-semibold sm:size-10" :class="avatarClass(conversation.id)" aria-hidden="true">
          {{ initials(conversation) }}
        </span>
        <div class="min-w-0 flex-1">
          <p class="truncate font-semibold">{{ name }}</p>
          <div class="flex min-w-0 items-center gap-2">
            <label
              class="relative inline-flex min-w-0 max-w-full items-center gap-1 rounded-full bg-muted px-2 py-0.5 text-xs font-medium"
              :class="conversation.machine_id ? 'text-foreground' : 'text-muted-foreground'"
            >
              <!-- Same pill as the apps: the machine, tap to change it. -->
              <IconBuildingStore class="size-3.5 shrink-0" aria-hidden="true" />
              <span class="truncate">{{ machineName ?? t('whatsapp.assignMachine') }}</span><IconChevronDown class="size-3.5 shrink-0" aria-hidden="true" />
              <select
                :value="conversation.machine_id ?? ''" :aria-label="t('whatsapp.machine')" class="absolute inset-0 cursor-pointer opacity-0"
                @change="emit('update', { machine_id: ($event.target as HTMLSelectElement).value || null })"
              >
                <option value="">{{ t('whatsapp.noMachine') }}</option>
                <option v-for="x in machines" :key="x.id" :value="x.id">{{ x.name }}</option>
              </select>
            </label>
            <span v-if="phone" class="hidden truncate text-[11px] text-muted-foreground sm:inline">{{ phone }}</span>
          </div>
        </div>
      </template>
      <a v-if="phone && !renaming" :href="`tel:${phone}`" class="flex size-10 shrink-0 items-center justify-center rounded-full hover:bg-muted" :aria-label="t('whatsapp.call', { phone })" :title="phone">
        <IconPhone class="size-5" />
      </a>
      <button
        v-if="!renaming" type="button" class="inline-flex h-9 shrink-0 items-center gap-1.5 rounded-md border px-3 text-xs font-medium hover:bg-muted"
        @click="emit('update', { status: conversation.status === 'open' ? 'done' : 'open' })"
      >
        <component :is="conversation.status === 'open' ? IconCheck : IconRotate" class="size-4" />
        <span class="hidden sm:inline">{{ conversation.status === 'open' ? t('whatsapp.markDone') : t('whatsapp.reopen') }}</span>
      </button>
      <DropdownMenu v-if="!renaming">
        <DropdownMenuTrigger as-child>
          <button type="button" class="flex size-10 shrink-0 items-center justify-center rounded-full hover:bg-muted data-[state=open]:bg-muted" :aria-label="t('inbox.moreActions')">
            <IconDots class="size-5" />
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent align="end" class="z-[70] w-56">
          <DropdownMenuItem @select="emit('update', { marked_unread: true })">
            <IconMail class="size-4" /> {{ t('inbox.markUnread') }}
          </DropdownMenuItem>
          <DropdownMenuItem @select="newName = conversation.custom_name ?? ''; renaming = true">
            <IconPencil class="size-4" /> {{ t('whatsapp.rename') }}
          </DropdownMenuItem>
          <DropdownMenuItem v-if="conversation.machine_id" as-child>
            <NuxtLink :to="`/machines/${conversation.machine_id}`"><IconBuildingStore class="size-4" /> {{ t('inbox.toMachine') }}</NuxtLink>
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>
    </header>

    <div ref="scroller" class="min-h-0 flex-1 overflow-y-auto overscroll-contain bg-muted/30 px-3 py-4 md:px-6" @scroll.passive="scrolled">
      <div v-if="loading || loadingOlder" class="flex justify-center py-3"><IconLoader2 class="size-5 animate-spin text-muted-foreground" /></div>
      <div v-if="failed" class="py-8 text-center text-sm text-muted-foreground">
        {{ t('whatsapp.loadFailed') }}
        <button type="button" class="ml-1 font-medium text-foreground underline" @click="chat.load()">{{ t('whatsapp.loadAgain') }}</button>
      </div>
      <template v-for="r in rows" :key="r.key">
        <p v-if="r.day" class="my-3 text-center text-xs text-muted-foreground"><span class="rounded-full bg-background px-3 py-1 shadow-sm">{{ r.day }}</span></p>
        <p v-if="r.key === firstUnreadKey" class="my-3 flex items-center gap-2 text-xs font-semibold text-emerald-700 dark:text-emerald-400" data-testid="new-divider">
          <span class="h-px flex-1 bg-emerald-600/35" />{{ t('whatsapp.newMessagesCount', { n: unreadAtOpen }, unreadAtOpen) }}<span class="h-px flex-1 bg-emerald-600/35" />
        </p>
        <MessageBubble
          :id="`wa-${r.key}`" :class="r.tight ? 'mb-0.5' : 'mb-3'" :message="r.m" :quoted="r.quoted" :sender="r.sender"
          :window-open="notice !== 'closed' && channelEnabled" :selected="selected === r.key" :file-url="chat.fileUrl"
          @select="selected = selected === r.key ? null : r.key"
          @reply="reply(r.m)" @react="react(r.m, $event)" @retry="retry(r.m)" @discard="chat.discard(r.m)"
          @retry-media="attempt(() => chat.retryMedia(r.m))" @open-image="image = $event; imageOf = r.m" @draw="draw(r.m)" @jump="jump(r.quotedKey)" @info="infoFor = r.m.id"
          @sized="atBottom && toBottom()"
        />
      </template>
      <div v-if="typing.length" class="mt-1 flex flex-col items-end gap-0.5" role="status" data-testid="typing-bubble">
        <span class="px-2 text-[11px] font-medium text-muted-foreground">{{ t('whatsapp.presence.typingBubble', { names: typing.join(', ') }, typing.length) }}</span>
        <span class="flex gap-1 rounded-2xl border border-dashed border-emerald-600/60 bg-emerald-50/60 px-3.5 py-3 dark:bg-emerald-950/30" aria-hidden="true">
          <span v-for="i in 3" :key="i" class="size-1.5 animate-bounce rounded-full bg-emerald-700 motion-reduce:animate-none dark:bg-emerald-400" :style="{ animationDelay: `${(i - 1) * 150}ms` }" />
        </span>
      </div>
    </div>

    <div class="relative"><button
      v-if="!atBottom" type="button" :aria-label="t('whatsapp.toNewest')"
      class="absolute bottom-3 right-4 flex h-10 items-center gap-1.5 rounded-full border bg-background px-3 text-xs font-medium shadow-md"
      @click="toBottom"
    >
      <span v-if="missed">{{ t('whatsapp.newMessages') }}</span><IconArrowDown class="size-4" />
    </button></div>

    <p v-if="problem" class="border-t bg-destructive/10 px-4 py-2 text-sm text-destructive" role="alert">{{ problem }}</p>
    <p v-if="!channelEnabled" class="border-t px-4 py-4 text-center text-sm text-muted-foreground">{{ t('whatsapp.errors.channel_disabled') }}</p>
    <div v-else-if="notice === 'closed'" class="flex flex-wrap items-center gap-3 border-t px-4 py-3 max-sm:pb-[max(0.75rem,env(safe-area-inset-bottom))]">
      <span class="flex size-10 shrink-0 items-center justify-center rounded-full bg-amber-100 text-amber-900 dark:bg-amber-900/60 dark:text-amber-100" aria-hidden="true">
        <IconClock class="size-5" />
      </span>
      <div class="min-w-0 flex-1 basis-56 text-sm">
        <p class="font-medium">{{ lastWrote ? t('whatsapp.closedSince', { name, time: lastWrote }) : t('whatsapp.closedNever', { name }) }}</p>
        <p class="text-xs text-muted-foreground">{{ t('whatsapp.closedHint') }}</p>
      </div>
      <button type="button" class="h-10 shrink-0 rounded-md bg-emerald-600 px-4 text-sm font-medium text-white hover:bg-emerald-700 max-sm:w-full" @click="templateOpen = true">
        {{ t('whatsapp.chooseTemplate') }}
      </button>
    </div>
    <template v-else>
      <div v-if="fasterReply" class="border-t border-amber-500/40 bg-amber-500/10 px-4 py-3 text-sm" role="alertdialog" :aria-label="t('whatsapp.fasterReply', { name: fasterReply.name })">
        <p class="font-medium">{{ t('whatsapp.fasterReply', { name: fasterReply.name }) }}</p>
        <p class="line-clamp-3 text-muted-foreground [overflow-wrap:anywhere]">„{{ fasterReply.text }}“</p>
        <div class="mt-2 flex flex-wrap gap-2">
          <button type="button" class="h-9 rounded-md bg-primary px-3 text-xs font-medium text-primary-foreground" @click="keepHeld">{{ t('whatsapp.doNotSend') }}</button>
          <button type="button" class="h-9 rounded-md border bg-background px-3 text-xs font-medium hover:bg-muted" @click="sendHeld">{{ t('whatsapp.sendAnyway') }}</button>
        </div>
      </div>
      <!-- One line above the field: when the window closes, who else is here. -->
      <div v-else-if="notice === 'closing' || readers.length" class="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 border-t px-4 pt-2 text-xs" role="status">
        <span v-if="notice === 'closing'" class="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 font-medium text-amber-900 dark:bg-amber-900/60 dark:text-amber-100">
          <IconClock class="size-3.5" /> {{ t('whatsapp.closesAt', { time: closesAt, left: timeLeft }) }}
        </span>
        <span v-else />
        <span v-if="readers.length" class="inline-flex items-center gap-1 text-muted-foreground" data-testid="readers">
          <IconEye class="size-3.5 shrink-0" />
          {{ t('whatsapp.presence.readingAlong', { names: readers.join(', ') }, readers.length) }}
        </span>
      </div>
      <MessageComposer
        :key="conversation.id" ref="composer" :conversation-id="conversation.id" :newest-id="newestId" :recipient="firstName(customerName) ?? name"
        :reply-label="replyTo ? author(replyTo) : null" :reply-preview="replyTo ? describe(replyTo) : null"
        @text="sendText" @files="sendFiles" @voice="sendVoice" @typing="emit('typing', $event)" @cancel-reply="replyTo = null"
      />
    </template>

    <div v-if="dragging" class="pointer-events-none absolute inset-2 flex items-center justify-center rounded-xl border-2 border-dashed border-emerald-600 bg-background/80 font-medium">
      {{ t('whatsapp.dropHere') }}
    </div>

    <MarkupEditor v-if="drawing" :url="drawing.url" @close="drawing = null" @send="sendDrawing" />
    <MessageInfoDialog :message-id="infoFor" :load="chat.messageInfo" :me="me ?? null" @close="infoFor = null" />
    <TemplateDialog :open="templateOpen" :customer-name="customerName" :load="chat.templates" :send="sendTemplate" @close="templateOpen = false" />

    <Teleport to="body">
      <div v-if="image" class="fixed inset-0 z-[80] flex items-center justify-center bg-black/90 p-2" role="dialog" aria-modal="true" @click="image = null" @keydown.esc="image = null">
        <img :src="image" alt="" class="max-h-full max-w-full object-contain">
        <button
          v-if="canDraw(imageOf)" type="button"
          class="absolute right-16 top-[max(0.75rem,env(safe-area-inset-top))] flex h-11 items-center gap-2 rounded-full bg-white/20 px-4 text-sm font-medium text-white"
          data-testid="viewer-draw" @click.stop="draw(imageOf!); image = null"
        >
          <IconPencil class="size-5" /> {{ t('whatsapp.markup.title') }}
        </button>
        <button type="button" autofocus class="absolute right-3 top-[max(0.75rem,env(safe-area-inset-top))] flex size-11 items-center justify-center rounded-full bg-white/20 text-white" :aria-label="t('common.close')">
          <IconX class="size-6" />
        </button>
      </div>
    </Teleport>
  </section>
</template>
