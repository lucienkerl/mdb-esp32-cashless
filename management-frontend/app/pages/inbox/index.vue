<script setup lang="ts">
// One inbox for everything customers send: WhatsApp chats and what they submit
// on the public machine page (fault reports and feedback in machine_feedback,
// product wishes in product_wishes). List + detail, see components/inbox/.
definePageMeta({ middleware: 'auth' })

const { t } = useI18n()
const { unread } = useWhatsAppInbox()
const { openTickets } = useInboxTickets()
const open = computed(() => unread.value + openTickets.value)
</script>

<template>
  <div class="flex flex-1 flex-col gap-4 p-4 md:p-6">
    <div class="flex items-baseline gap-3">
      <h1 class="text-2xl font-bold tracking-tight">{{ t('inbox.title') }}</h1>
      <span v-if="open" class="text-sm text-muted-foreground">{{ t('inbox.openCount', { n: open }) }}</span>
    </div>
    <InboxView />
  </div>
</template>
