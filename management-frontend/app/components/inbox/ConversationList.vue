<script setup lang="ts">
import { IconSearch } from '@tabler/icons-vue'
import { computed, ref } from 'vue'
import { activeColleagues, conversationName, filterConversations, presenceLabel, type Presence, type WhatsAppConversation } from '~/lib/whatsapp'
import { timeAgo } from '~/lib/utils'

const props = defineProps<{
  conversations: WhatsAppConversation[]
  selectedId: string | null
  loaded: boolean
  failed: boolean
  machineNames: Record<string, string>
  presence: Presence[]
  presenceNow: number
}>()
const emit = defineEmits<{ select: [id: string], reload: [] }>()
const { t } = useI18n()

const FILTERS = ['open', 'unread', 'done', 'all'] as const
const filter = ref<typeof FILTERS[number]>('open')
const search = ref('')
const shown = computed(() => filterConversations(props.conversations, filter.value, search.value))

const user = useSupabaseUser() as any
const colleagues = (id: string) =>
  presenceLabel(activeColleagues(props.presence, id, user.value?.id ?? user.value?.sub ?? null, props.presenceNow))

function preview(c: WhatsAppConversation): string {
  const icon = { image: '📷', video: '🎬', voice: '🎤', audio: '🎵', document: '📄', sticker: '🏷️', location: '📍', contacts: '👤' }[c.last_message_type as string]
  const text = c.last_message_preview
    || (c.last_message_type && c.last_message_type !== 'text' ? t(`whatsapp.types.${c.last_message_type}`) : '')
  return [c.last_message_direction === 'out' && `${t('whatsapp.us')}:`, icon, text].filter(Boolean).join(' ')
}
</script>

<template>
  <div class="flex min-h-0 flex-col">
    <div class="space-y-2 border-b p-3">
      <label class="relative block">
        <IconSearch class="absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
        <input
          v-model="search" type="search" :placeholder="t('whatsapp.search')" :aria-label="t('whatsapp.search')"
          class="h-9 w-full rounded-md border border-input bg-background pl-8 pr-3 text-base focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring md:text-sm"
        >
      </label>
      <div class="flex gap-1 overflow-x-auto">
        <button
          v-for="f in FILTERS" :key="f" type="button" :aria-pressed="filter === f"
          class="shrink-0 rounded-full px-3 py-1.5 text-xs font-medium transition-colors"
          :class="filter === f ? 'bg-primary text-primary-foreground' : 'bg-muted text-muted-foreground hover:text-foreground'"
          @click="filter = f"
        >
          {{ t(`whatsapp.filter.${f}`) }}
        </button>
      </div>
    </div>

    <div v-if="failed && !conversations.length" class="p-6 text-center text-sm text-muted-foreground">
      {{ t('whatsapp.loadFailed') }}
      <button type="button" class="mt-2 block w-full font-medium text-foreground underline" @click="emit('reload')">{{ t('whatsapp.loadAgain') }}</button>
    </div>
    <p v-else-if="!loaded" class="p-6 text-center text-sm text-muted-foreground">{{ t('common.loading') }}</p>
    <p v-else-if="!shown.length" class="p-6 text-center text-sm text-muted-foreground">
      {{ conversations.length ? t('whatsapp.noMatches') : t('whatsapp.empty') }}
    </p>

    <ul v-else class="min-h-0 flex-1 overflow-y-auto">
      <li v-for="c in shown" :key="c.id">
        <button
          type="button" class="flex w-full items-center gap-3 border-b px-3 py-3 text-left transition-colors hover:bg-muted/60"
          :class="c.id === selectedId && 'bg-muted'" :aria-current="c.id === selectedId || undefined"
          @click="emit('select', c.id)"
        >
          <span class="flex size-10 shrink-0 items-center justify-center rounded-full bg-emerald-600/15 font-medium text-emerald-700 dark:text-emerald-300">
            {{ conversationName(c).replace(/^[@+]/, '').charAt(0).toUpperCase() }}
          </span>
          <span class="min-w-0 flex-1">
            <span class="flex items-baseline justify-between gap-2">
              <span class="truncate text-sm" :class="c.unread_count ? 'font-semibold' : 'font-medium'">{{ conversationName(c) }}</span>
              <span v-if="c.last_message_at" class="shrink-0 text-[11px] text-muted-foreground">{{ timeAgo(c.last_message_at, t) }}</span>
            </span>
            <span class="flex items-center justify-between gap-2">
              <span v-if="colleagues(c.id)" class="truncate text-xs font-medium text-amber-700 dark:text-amber-400">{{ t(`whatsapp.presence.${colleagues(c.id)!.state}Short`, { names: colleagues(c.id)!.names }) }}</span>
              <span v-else class="truncate text-xs" :class="c.unread_count ? 'text-foreground' : 'text-muted-foreground'">{{ preview(c) }}</span>
              <span v-if="c.unread_count" class="flex h-5 min-w-5 shrink-0 items-center justify-center rounded-full bg-emerald-600 px-1.5 text-[11px] font-semibold tabular-nums text-white">{{ c.unread_count }}</span>
            </span>
            <span v-if="c.machine_id && machineNames[c.machine_id]" class="mt-0.5 block truncate text-[11px] text-muted-foreground">{{ machineNames[c.machine_id] }}</span>
          </span>
        </button>
      </li>
    </ul>
  </div>
</template>
