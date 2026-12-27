<script setup lang="ts">
import { IconCheck, IconClock, IconLoader2 } from '@tabler/icons-vue'
import { computed, ref, watch } from 'vue'
import { infoReaders, infoTimeline, type MessageInfo } from '~/lib/whatsapp'
import { formatDateTime } from '~/lib/utils'

const props = defineProps<{
  /** Message to show; null = closed. */
  messageId: string | null
  load: (id: string) => Promise<MessageInfo>
  me: string | null
}>()
const emit = defineEmits<{ close: [] }>()
const { t, locale } = useI18n()

const info = ref<MessageInfo | null>(null)
const failed = ref(false)
watch(() => props.messageId, async (id) => {
  info.value = null
  failed.value = false
  if (!id) return
  try {
    const answer = await props.load(id)
    if (props.messageId === id) info.value = answer
  } catch {
    if (props.messageId === id) failed.value = true
  }
}, { immediate: true })

const timeline = computed(() => (info.value ? infoTimeline(info.value) : []))
const readers = computed(() => (info.value ? infoReaders(info.value, props.me) : { read: [], notYet: [] }))
const sender = computed(() => info.value?.members.find(m => m.user_id === info.value?.sent_by)?.name ?? null)
const name = (m: { user_id: string, name: string }) => (m.user_id === props.me ? t('whatsapp.info.you') : m.name)
const when = (at: string) => formatDateTime(at, locale.value)
</script>

<template>
  <AppModal :open="!!messageId" :title="t('whatsapp.info.title')" size="sm" @update:open="(v: boolean) => { if (!v) emit('close') }">
    <div v-if="failed" class="text-sm text-destructive">{{ t('whatsapp.info.failed') }}</div>
    <div v-else-if="!info" class="flex justify-center py-6"><IconLoader2 class="size-5 animate-spin text-muted-foreground" /></div>
    <div v-else class="space-y-5 text-sm">
      <section>
        <dl class="space-y-1.5">
          <div v-for="row in timeline" :key="row.event" class="flex justify-between gap-4">
            <dt class="text-muted-foreground">
              {{ row.event === 'written' && sender ? t('whatsapp.info.writtenBy', { name: sender }) : t(`whatsapp.info.event.${row.event}`) }}
            </dt>
            <dd class="tabular-nums">{{ when(row.at) }}</dd>
          </div>
        </dl>
        <p v-if="info.error_text" class="mt-2 text-xs text-destructive">{{ info.error_text }}</p>
      </section>

      <section>
        <h3 class="mb-1.5 text-xs font-medium uppercase tracking-wide text-muted-foreground">{{ t('whatsapp.info.readBy') }}</h3>
        <ul class="space-y-1.5">
          <li v-for="m in readers.read" :key="m.user_id" class="flex items-center justify-between gap-4">
            <span class="flex items-center gap-1.5"><IconCheck class="size-4 text-emerald-600" />{{ name(m) }}</span>
            <span class="tabular-nums text-muted-foreground">{{ when(m.read_at!) }}</span>
          </li>
          <li v-if="!readers.read.length" class="text-muted-foreground">{{ t('whatsapp.info.nobody') }}</li>
        </ul>
      </section>

      <section v-if="readers.notYet.length">
        <h3 class="mb-1.5 text-xs font-medium uppercase tracking-wide text-muted-foreground">{{ t('whatsapp.info.notYet') }}</h3>
        <ul class="space-y-1.5">
          <li v-for="m in readers.notYet" :key="m.user_id" class="flex items-center gap-1.5 text-muted-foreground">
            <IconClock class="size-4" />{{ name(m) }}
          </li>
        </ul>
      </section>
    </div>
  </AppModal>
</template>
