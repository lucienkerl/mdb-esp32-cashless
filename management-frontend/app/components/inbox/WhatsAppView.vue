<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import type { WhatsAppConversation } from '~/lib/whatsapp'
import ChatView from './ChatView.vue'
import ConversationList from './ConversationList.vue'

const { t } = useI18n()
const route = useRoute()
const router = useRouter()
const supabase = useSupabaseClient() as any
const inbox = useWhatsAppInbox()
const { conversations, channelEnabled, loaded, failed } = inbox

const selectedId = computed(() => (typeof route.query.conversation === 'string' ? route.query.conversation : null))
const selected = computed(() => conversations.value.find(c => c.id === selectedId.value) ?? null)
const error = ref('')

// Opening a chat is a history step, so the phone's back gesture closes it.
const open = (id: string) => router[selectedId.value ? 'replace' : 'push']({ query: { conversation: id } })
const close = () => router.replace({ query: {} })

const { list: presence, now: presenceNow, setTyping } = useWhatsAppPresence(selectedId)

const machines = ref<{ id: string, name: string }[]>([])
const machineNames = computed(() => Object.fromEntries(machines.value.map(m => [m.id, m.name])))
onMounted(async () => {
  const { data } = await supabase.from('vendingMachine').select('id, name').order('name')
  machines.value = (data ?? []).filter((m: any) => m.name)
})

async function update(id: string, patch: Partial<Pick<WhatsAppConversation, 'status' | 'machine_id' | 'custom_name'>>) {
  error.value = ''
  try {
    await inbox.update(id, patch)
  } catch {
    error.value = t('whatsapp.actionFailed')
  }
}
</script>

<template>
  <div class="flex min-h-0 flex-1 flex-col">
    <p v-if="error" class="mb-2 text-sm text-destructive" role="alert">{{ error }}</p>
    <div class="grid overflow-hidden rounded-xl border bg-card md:h-[calc(100dvh-10rem)] md:grid-cols-[20rem_minmax(0,1fr)]">
      <ConversationList
        class="md:border-r" :conversations="conversations" :selected-id="selectedId" :loaded="loaded" :failed="failed"
        :machine-names="machineNames" :presence="presence" :presence-now="presenceNow" @select="open" @reload="inbox.refresh()"
      />
      <div v-if="selected" class="fixed inset-0 z-[60] min-h-0 min-w-0 bg-background md:static md:z-auto">
        <ChatView
          class="h-full" :conversation="selected" :channel-enabled="channelEnabled" :machines="machines"
          :presence="presence" :presence-now="presenceNow" @typing="setTyping"
          @back="close" @update="update(selected!.id, $event)"
        />
      </div>
      <p v-else class="hidden items-center justify-center p-6 text-sm text-muted-foreground md:flex">
        {{ selectedId && loaded ? t('whatsapp.errors.conversation_not_found') : t('whatsapp.choose') }}
      </p>
    </div>
  </div>
</template>
