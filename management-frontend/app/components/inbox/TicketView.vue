<script setup lang="ts">
import { IconAlertTriangle, IconArrowLeft, IconBulb, IconCheck, IconMail, IconMessage, IconRotate, IconTrash, IconX } from '@tabler/icons-vue'
import type { InboxTicket, TicketStatus, TicketType } from '~/lib/inbox'
import { formatDateTime } from '~/lib/utils'

const props = defineProps<{ ticket: InboxTicket, admin: boolean }>()
const emit = defineEmits<{ back: [], status: [status: TicketStatus], remove: [] }>()
const { t, locale } = useI18n()

const ICON: Record<TicketType, unknown> = { problem: IconAlertTriangle, feedback: IconMessage, wish: IconBulb }
const TONE: Record<TicketType, string> = {
  problem: 'bg-red-100 text-red-800 dark:bg-red-900/60 dark:text-red-100',
  feedback: 'bg-blue-100 text-blue-800 dark:bg-blue-900/60 dark:text-blue-100',
  wish: 'bg-amber-100 text-amber-900 dark:bg-amber-900/60 dark:text-amber-100',
}
const mailto = () => `mailto:${props.ticket.email}?subject=${encodeURIComponent(`Re: ${t(`inbox.kind.${props.ticket.type}`)}`)}`

function remove() {
  if (confirm(t('inbox.confirmDelete'))) emit('remove')
}
</script>

<template>
  <section class="flex min-h-0 min-w-0 flex-col bg-background" :aria-label="t(`inbox.kind.${ticket.type}`)">
    <header class="flex items-center gap-2 border-b px-2 py-2 pt-[max(0.5rem,env(safe-area-inset-top))] md:px-4 md:pt-2">
      <button type="button" class="flex size-10 shrink-0 items-center justify-center rounded-full hover:bg-muted md:hidden" :aria-label="t('whatsapp.back')" @click="emit('back')">
        <IconArrowLeft class="size-5" />
      </button>
      <span class="flex size-10 shrink-0 items-center justify-center rounded-full" :class="TONE[ticket.type]" aria-hidden="true">
        <component :is="ICON[ticket.type]" class="size-5" />
      </span>
      <div class="min-w-0 flex-1">
        <p class="truncate font-semibold">{{ t(`inbox.kind.${ticket.type}`) }}</p>
        <NuxtLink :to="`/machines/${ticket.machine_id}`" class="block truncate text-xs text-muted-foreground hover:underline">
          {{ ticket.machine_name || t('inbox.unknownMachine') }}
        </NuxtLink>
      </div>
      <template v-if="admin">
        <button
          v-if="ticket.status === 'new'" type="button"
          class="inline-flex h-9 shrink-0 items-center gap-1.5 rounded-md border px-3 text-xs font-medium hover:bg-muted"
          @click="emit('status', 'reviewed')"
        >
          <IconCheck class="size-4" /> {{ t('inbox.markReviewed') }}
        </button>
        <button
          v-else type="button"
          class="inline-flex h-9 shrink-0 items-center gap-1.5 rounded-md border px-3 text-xs font-medium hover:bg-muted"
          @click="emit('status', 'new')"
        >
          <IconRotate class="size-4" /> {{ t('inbox.reopen') }}
        </button>
      </template>
    </header>

    <div class="min-h-0 flex-1 space-y-4 overflow-y-auto p-4 md:p-6">
      <p class="text-xs text-muted-foreground">
        {{ formatDateTime(ticket.created_at, locale) }} · {{ t('inbox.fromMachinePage') }}
        <template v-if="ticket.status !== 'new'"> · {{ t(`inbox.status_${ticket.status}`) }}</template>
      </p>
      <p class="whitespace-pre-wrap text-sm leading-relaxed [overflow-wrap:anywhere]">{{ ticket.message }}</p>
      <div class="flex flex-wrap gap-2 border-t pt-4">
        <a v-if="ticket.email" :href="mailto()" class="inline-flex h-9 items-center gap-1.5 rounded-md border px-3 text-xs font-medium hover:bg-muted">
          <IconMail class="size-4" /> {{ t('inbox.replyByEmail', { email: ticket.email }) }}
        </a>
        <p v-else class="text-xs text-muted-foreground">{{ t('inbox.noReplyAddress') }}</p>
      </div>
      <div v-if="admin" class="flex flex-wrap gap-2">
        <button
          v-if="ticket.status === 'new'" type="button"
          class="inline-flex h-9 items-center gap-1.5 rounded-md border px-3 text-xs font-medium hover:bg-muted"
          @click="emit('status', 'dismissed')"
        >
          <IconX class="size-4" /> {{ t('inbox.markDismissed') }}
        </button>
        <button
          type="button" class="inline-flex h-9 items-center gap-1.5 rounded-md border border-destructive/30 px-3 text-xs font-medium text-destructive hover:bg-destructive/10"
          @click="remove"
        >
          <IconTrash class="size-4" /> {{ t('common.delete') }}
        </button>
      </div>
    </div>
  </section>
</template>
