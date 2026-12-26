<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { ticketKey, type InboxTicket, type TicketStatus } from '~/lib/inbox'
import type { WhatsAppConversation } from '~/lib/whatsapp'
import ChatView from './ChatView.vue'
import InboxList from './InboxList.vue'
import TicketView from './TicketView.vue'

const { t } = useI18n()
const route = useRoute()
const router = useRouter()
const supabase = useSupabaseClient() as any
const { role } = useOrganization()
const inbox = useWhatsAppInbox()
const { conversations, channelEnabled, visible: whatsappVisible, loaded, failed } = inbox
const tickets = useInboxTickets()
onMounted(() => { tickets.load() })
useAppResume().onResume(() => tickets.load())

// One list for chats (`?conversation=<id>`) and tickets (`?ticket=f-<id>|w-<id>`).
const query = (k: string) => (typeof route.query[k] === 'string' ? route.query[k] as string : null)
const selectedId = computed(() => query('conversation'))
const selected = computed(() => conversations.value.find(c => c.id === selectedId.value) ?? null)
const selectedTicket = computed(() => tickets.tickets.value.find(x => ticketKey(x) === query('ticket')) ?? null)
const selectedKey = computed(() => (selectedId.value ? `c-${selectedId.value}` : query('ticket')))
const error = ref('')

// Opening one is a history step, so the phone's back gesture closes it.
function open(key: string) {
  const q = key.startsWith('c-') ? { conversation: key.slice(2) } : { ticket: key }
  router[selectedKey.value ? 'replace' : 'push']({ query: q })
}
const close = () => router.replace({ query: {} })

const { list: presence, now: presenceNow, setTyping } = useWhatsAppPresence(selectedId)

// Fill the window below whatever sits above (header, tabs, update banner), so
// the composer is never pushed below the fold. Phones show the chat full screen.
const frame = ref<HTMLElement | null>(null)
const frameHeight = ref<string | undefined>()
function fitFrame() {
  const el = frame.value
  if (!el || window.innerWidth < 768) { frameHeight.value = undefined; return }
  const top = el.getBoundingClientRect().top + window.scrollY
  const below = Number.parseFloat(getComputedStyle(el.parentElement!.parentElement!).paddingBottom) || 0
  frameHeight.value = `${Math.max(320, window.innerHeight - top - below)}px`
}
let watcher: ResizeObserver | undefined
onMounted(() => {
  fitFrame()
  window.addEventListener('resize', fitFrame)
  watcher = new ResizeObserver(fitFrame)
  watcher.observe(document.body)
})
onUnmounted(() => {
  window.removeEventListener('resize', fitFrame)
  watcher?.disconnect()
})

const machines = ref<{ id: string, name: string }[]>([])
const machineNames = computed(() => Object.fromEntries(machines.value.map(m => [m.id, m.name])))
onMounted(async () => {
  const { data } = await supabase.from('vendingMachine').select('id, name').order('name')
  machines.value = (data ?? []).filter((m: any) => m.name)
})

async function update(id: string, patch: Partial<Pick<WhatsAppConversation, 'status' | 'machine_id' | 'custom_name' | 'marked_unread'>>) {
  error.value = ''
  // Put back on unread from inside the chat: leave it, or opening it clears the mark again.
  if (patch.marked_unread && id === selectedId.value) close()
  try {
    await inbox.update(id, patch)
  } catch {
    error.value = t('whatsapp.actionFailed')
  }
}

async function ticketStatus(ticket: InboxTicket, status: TicketStatus) {
  error.value = ''
  try {
    await tickets.setStatus(ticket, status)
  } catch {
    error.value = t('whatsapp.actionFailed')
  }
}
async function removeTicket(ticket: InboxTicket) {
  error.value = ''
  try {
    await tickets.remove(ticket)
    close()
  } catch {
    error.value = t('whatsapp.actionFailed')
  }
}
const listLoaded = computed(() => tickets.loaded.value && (loaded.value || !whatsappVisible.value))
</script>

<template>
  <div class="flex min-h-0 flex-1 flex-col">
    <p v-if="error" class="mb-2 text-sm text-destructive" role="alert">{{ error }}</p>
    <div
      ref="frame" class="grid grid-cols-[minmax(0,1fr)] overflow-hidden rounded-xl border bg-card md:h-[calc(100dvh-10rem)] md:grid-cols-[22rem_minmax(0,1fr)]"
      :style="frameHeight ? { height: frameHeight } : undefined"
    >
      <InboxList
        class="md:border-r" :chats="conversations" :tickets="tickets.tickets.value" :whatsapp="whatsappVisible"
        :selected-key="selectedKey" :loaded="listLoaded" :failed="failed"
        :machine-names="machineNames" :presence="presence" :presence-now="presenceNow"
        @select="open" @reload="inbox.refresh(); tickets.load()" @update="update"
      />
      <div v-if="selected" class="fixed inset-0 z-[60] min-h-0 min-w-0 bg-background md:static md:z-auto">
        <ChatView
          class="h-full" :conversation="selected" :channel-enabled="channelEnabled" :machines="machines"
          :presence="presence" :presence-now="presenceNow" @typing="setTyping"
          @back="close" @update="update(selected!.id, $event)"
        />
      </div>
      <div v-else-if="selectedTicket" class="fixed inset-0 z-[60] min-h-0 min-w-0 bg-background md:static md:z-auto">
        <TicketView
          class="h-full" :ticket="selectedTicket" :admin="role === 'admin'"
          @back="close" @status="ticketStatus(selectedTicket!, $event)" @remove="removeTicket(selectedTicket!)"
        />
      </div>
      <p v-else class="hidden items-center justify-center p-6 text-sm text-muted-foreground md:flex">
        {{ selectedId && loaded ? t('whatsapp.errors.conversation_not_found') : t('inbox.choose') }}
      </p>
    </div>
  </div>
</template>
