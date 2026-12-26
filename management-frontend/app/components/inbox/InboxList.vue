<script setup lang="ts">
import { IconAlertTriangle, IconBuildingStore, IconBulb, IconCheck, IconDots, IconLock, IconMail, IconMailOpened, IconMessage, IconRotate, IconSearch } from '@tabler/icons-vue'
import { computed, ref, watch } from 'vue'
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from '@/components/ui/dropdown-menu'
import { avatarClass, inboxEntries, initials, isUnread, openCounts, type InboxTicket, type KindFilter, type StatusFilter, type TicketType } from '~/lib/inbox'
import { activeColleagues, conversationName, listTime, presenceLabel, windowLeftMs, type Presence, type WhatsAppConversation } from '~/lib/whatsapp'

const props = defineProps<{
  chats: WhatsAppConversation[]
  tickets: InboxTicket[]
  /** Without a number the WhatsApp filter is not offered. */
  whatsapp: boolean
  selectedKey: string | null
  loaded: boolean
  failed: boolean
  machineNames: Record<string, string>
  presence: Presence[]
  presenceNow: number
}>()
const emit = defineEmits<{
  select: [key: string]
  reload: []
  update: [id: string, patch: Partial<Pick<WhatsAppConversation, 'status' | 'marked_unread'>>]
}>()
const { t, locale } = useI18n()

const STATUS: StatusFilter[] = ['open', 'unread', 'done', 'all']
const status = ref<StatusFilter>('open')
const kind = ref<KindFilter>('all')
const search = ref('')
const counts = computed(() => openCounts(props.chats, props.tickets))
const kinds = computed(() => {
  const list: KindFilter[] = ['all']
  if (props.whatsapp) list.push('whatsapp')
  for (const k of ['problem', 'feedback', 'wish'] as const) if (counts.value[k] || props.tickets.some(x => x.type === k)) list.push(k)
  return list
})
// Tickets have no "unread"; picking it narrows the list to chats.
watch(status, (s) => { if (s === 'unread' && kind.value !== 'all' && kind.value !== 'whatsapp') kind.value = 'all' })
const statuses = computed(() => (props.whatsapp ? STATUS : STATUS.filter(s => s !== 'unread')))
const shown = computed(() => inboxEntries(props.chats, props.tickets, status.value, kind.value, search.value))
// Counts where they help: everything open, and the unread chats.
const statusCount = (f: StatusFilter) =>
  f === 'open' ? inboxEntries(props.chats, props.tickets, 'open', kind.value, '').length : f === 'unread' ? counts.value.whatsapp : 0
/** The 24 hours are over: only a template reaches the customer. */
const windowClosed = (c: WhatsAppConversation) => !!c.last_inbound_at && windowLeftMs(c.last_inbound_at, props.presenceNow) <= 0

const kindLabel = (k: KindFilter) => (k === 'all' ? t('whatsapp.filter.all') : k === 'whatsapp' ? 'WhatsApp' : t(`inbox.kind.${k}`))
const kindCount = (k: KindFilter) => (k === 'all' ? counts.value.all : counts.value[k])

const user = useSupabaseUser() as any
const colleagues = (id: string) =>
  presenceLabel(activeColleagues(props.presence, id, user.value?.id ?? user.value?.sub ?? null, props.presenceNow))

function preview(c: WhatsAppConversation): string {
  const text = c.last_message_preview
    || (c.last_message_type && c.last_message_type !== 'text' ? t(`whatsapp.types.${c.last_message_type}`) : '')
  return [c.last_message_direction === 'out' && `${t('whatsapp.us')}:`, text].filter(Boolean).join(' ')
}

const TICKET_ICON: Record<TicketType, unknown> = { problem: IconAlertTriangle, feedback: IconMessage, wish: IconBulb }
const TICKET_TONE: Record<TicketType, string> = {
  problem: 'bg-red-100 text-red-800 dark:bg-red-900/60 dark:text-red-100',
  feedback: 'bg-blue-100 text-blue-800 dark:bg-blue-900/60 dark:text-blue-100',
  wish: 'bg-amber-100 text-amber-900 dark:bg-amber-900/60 dark:text-amber-100',
}
</script>

<template>
  <div class="flex min-h-0 flex-col">
    <div class="space-y-2 border-b p-3">
      <label class="relative block">
        <IconSearch class="absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
        <input
          v-model="search" type="search" :placeholder="t('inbox.search')" :aria-label="t('inbox.search')"
          class="h-9 w-full rounded-md border border-input bg-background pl-8 pr-3 text-base focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring md:text-sm"
        >
      </label>
      <div class="flex gap-1 overflow-x-auto" role="group" :aria-label="t('inbox.statusFilter')">
        <button
          v-for="f in statuses" :key="f" type="button" :aria-pressed="status === f"
          class="shrink-0 rounded-full px-3 py-1.5 text-xs font-medium transition-colors"
          :class="status === f ? 'bg-primary text-primary-foreground' : 'bg-muted text-muted-foreground hover:text-foreground'"
          @click="status = f"
        >
          {{ t(`whatsapp.filter.${f}`) }}<span v-if="statusCount(f)" class="ml-1 tabular-nums opacity-80">{{ statusCount(f) }}</span>
        </button>
      </div>
      <div v-if="kinds.length > 2" class="flex flex-wrap gap-1" role="group" :aria-label="t('inbox.kindFilter')">
        <button
          v-for="k in kinds" :key="k" type="button" :aria-pressed="kind === k"
          :disabled="status === 'unread' && k !== 'all' && k !== 'whatsapp'"
          class="inline-flex shrink-0 items-center gap-1 rounded-full border px-2.5 py-1 text-xs font-medium transition-colors disabled:opacity-40"
          :class="kind === k ? 'border-foreground bg-foreground text-background' : 'border-input hover:bg-muted'"
          @click="kind = k"
        >
          {{ kindLabel(k) }}
          <span v-if="kindCount(k)" class="tabular-nums opacity-80">{{ kindCount(k) }}</span>
        </button>
      </div>
    </div>

    <div v-if="failed && !chats.length && !tickets.length" class="p-6 text-center text-sm text-muted-foreground">
      {{ t('whatsapp.loadFailed') }}
      <button type="button" class="mt-2 block w-full font-medium text-foreground underline" @click="emit('reload')">{{ t('whatsapp.loadAgain') }}</button>
    </div>
    <p v-else-if="!loaded" class="p-6 text-center text-sm text-muted-foreground">{{ t('common.loading') }}</p>
    <p v-else-if="!shown.length" class="p-6 text-center text-sm text-muted-foreground">
      {{ chats.length || tickets.length ? t('inbox.noMatches') : t('inbox.empty') }}
    </p>

    <ul v-else class="min-h-0 flex-1 overflow-y-auto">
      <li v-for="e in shown" :key="e.key" class="group relative border-b">
        <template v-if="e.kind === 'chat'">
          <button
            type="button" class="flex w-full items-start gap-3 px-3 py-3 pr-11 text-left transition-colors hover:bg-muted/60"
            :class="e.key === selectedKey && 'bg-muted'" :aria-current="e.key === selectedKey || undefined"
            @click="emit('select', e.key)"
          >
            <span class="flex size-10 shrink-0 items-center justify-center rounded-full text-sm font-semibold" :class="avatarClass(e.chat.id)" aria-hidden="true">
              {{ initials(e.chat) }}
            </span>
            <span class="min-w-0 flex-1">
              <span class="flex items-baseline justify-between gap-2">
                <span class="truncate text-sm" :class="isUnread(e.chat) ? 'font-semibold' : 'font-medium'">{{ conversationName(e.chat) }}</span>
                <span
                  v-if="e.chat.last_message_at" class="shrink-0 text-[11px]"
                  :class="isUnread(e.chat) ? 'font-semibold text-emerald-700 dark:text-emerald-400' : 'text-muted-foreground'"
                >{{ listTime(e.chat.last_message_at, locale, t('whatsapp.yesterday'), presenceNow) }}</span>
              </span>
              <span class="flex items-center justify-between gap-2">
                <span v-if="colleagues(e.chat.id)" class="truncate text-xs font-medium text-amber-700 dark:text-amber-400">{{ t(`whatsapp.presence.${colleagues(e.chat.id)!.state}Short`, { names: colleagues(e.chat.id)!.names }) }}</span>
                <span v-else class="truncate text-xs" :class="isUnread(e.chat) ? 'text-foreground' : 'text-muted-foreground'">{{ preview(e.chat) }}</span>
                <span v-if="e.chat.unread_count" class="flex h-5 min-w-5 shrink-0 items-center justify-center rounded-full bg-emerald-600 px-1.5 text-[11px] font-semibold tabular-nums text-white">{{ e.chat.unread_count }}</span>
                <span v-else-if="e.chat.marked_unread" class="size-2.5 shrink-0 rounded-full bg-emerald-600" :title="t('inbox.markedUnread')">
                  <span class="sr-only">{{ t('inbox.markedUnread') }}</span>
                </span>
              </span>
              <span class="mt-1 flex flex-wrap items-center gap-1.5 text-[11px] text-muted-foreground">
                <span v-if="whatsapp && kinds.length > 2">WhatsApp</span>
                <span v-if="e.chat.machine_id && machineNames[e.chat.machine_id]" class="inline-flex min-w-0 items-center gap-1 truncate rounded-full bg-muted px-1.5 py-px text-foreground/80">
                  <IconBuildingStore class="size-3 shrink-0" />{{ machineNames[e.chat.machine_id] }}
                </span>
                <span v-if="windowClosed(e.chat) && !colleagues(e.chat.id)" class="inline-flex items-center gap-1" data-testid="window-closed">
                  <IconLock class="size-3" />{{ t('whatsapp.windowClosedShort') }}
                </span>
              </span>
            </span>
          </button>
          <DropdownMenu>
            <DropdownMenuTrigger as-child>
              <button
                type="button" :aria-label="t('inbox.more', { name: conversationName(e.chat) })"
                class="absolute right-2 top-2.5 flex size-8 items-center justify-center rounded-md text-muted-foreground hover:bg-muted hover:text-foreground focus-visible:opacity-100 data-[state=open]:bg-muted data-[state=open]:opacity-100 md:opacity-0 md:group-hover:opacity-100"
              >
                <IconDots class="size-4" />
              </button>
            </DropdownMenuTrigger>
            <DropdownMenuContent align="end" class="w-56">
              <DropdownMenuItem v-if="!isUnread(e.chat)" @select="emit('update', e.chat.id, { marked_unread: true })">
                <IconMail class="size-4" /> {{ t('inbox.markUnread') }}
              </DropdownMenuItem>
              <DropdownMenuItem v-else-if="e.chat.marked_unread && !e.chat.unread_count" @select="emit('update', e.chat.id, { marked_unread: false })">
                <IconMailOpened class="size-4" /> {{ t('inbox.markRead') }}
              </DropdownMenuItem>
              <DropdownMenuItem @select="emit('update', e.chat.id, { status: e.chat.status === 'open' ? 'done' : 'open' })">
                <component :is="e.chat.status === 'open' ? IconCheck : IconRotate" class="size-4" />
                {{ e.chat.status === 'open' ? t('whatsapp.markDone') : t('whatsapp.reopen') }}
              </DropdownMenuItem>
            </DropdownMenuContent>
          </DropdownMenu>
        </template>

        <button
          v-else type="button" class="flex w-full items-start gap-3 px-3 py-3 text-left transition-colors hover:bg-muted/60"
          :class="[e.key === selectedKey && 'bg-muted', e.ticket.status !== 'new' && 'opacity-70']" :aria-current="e.key === selectedKey || undefined"
          @click="emit('select', e.key)"
        >
          <span class="flex size-10 shrink-0 items-center justify-center rounded-full" :class="TICKET_TONE[e.ticket.type]" aria-hidden="true">
            <component :is="TICKET_ICON[e.ticket.type]" class="size-5" />
          </span>
          <span class="min-w-0 flex-1">
            <span class="flex items-baseline justify-between gap-2">
              <span class="truncate text-sm" :class="e.ticket.status === 'new' ? 'font-semibold' : 'font-medium'">
                {{ t(`inbox.kind.${e.ticket.type}`) }} · {{ e.ticket.machine_name || t('inbox.unknownMachine') }}
              </span>
              <span class="shrink-0 text-[11px] text-muted-foreground">{{ listTime(e.ticket.created_at, locale, t('whatsapp.yesterday'), presenceNow) }}</span>
            </span>
            <span class="block truncate text-xs" :class="e.ticket.status === 'new' ? 'text-foreground' : 'text-muted-foreground'">{{ e.ticket.message }}</span>
            <span class="mt-1 block text-[11px] text-muted-foreground">
              {{ t('inbox.fromMachinePage') }}<template v-if="e.ticket.status !== 'new'"> · {{ t(`inbox.status_${e.ticket.status}`) }}</template>
            </span>
          </span>
        </button>
      </li>
    </ul>
  </div>
</template>
