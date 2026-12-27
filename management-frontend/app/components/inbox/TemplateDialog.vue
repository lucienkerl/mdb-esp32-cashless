<script setup lang="ts">
import { IconAlertTriangle, IconLoader2 } from '@tabler/icons-vue'
import { computed, ref, watch } from 'vue'
import { templateCostTier, templatePreview, type WhatsAppTemplate } from '~/lib/whatsapp'
import { WhatsAppError } from '~/composables/useWhatsAppInbox'

const props = defineProps<{
  open: boolean
  /** First value to suggest for the first placeholder, usually the customer's name. */
  customerName: string | null
  load: () => Promise<WhatsAppTemplate[]>
  send: (t: WhatsAppTemplate, params: string[]) => Promise<void>
}>()
const emit = defineEmits<{ close: [] }>()
const { t } = useI18n()

const list = ref<WhatsAppTemplate[] | null>(null)
const failed = ref<string | null>(null)
const chosen = ref<WhatsAppTemplate | null>(null)
const values = ref<string[]>([])
const sending = ref(false)

watch(() => props.open, async (open) => {
  list.value = null
  failed.value = null
  chosen.value = null
  if (!open) return
  try {
    list.value = await props.load()
    const usable = list.value.filter(x => x.supported)
    if (usable.length === 1) pick(usable[0]!)
  } catch (err) {
    failed.value = err instanceof WhatsAppError ? err.code : 'network'
  }
}, { immediate: true })

function pick(x: WhatsAppTemplate) {
  chosen.value = x
  values.value = x.params.map((_, i) => (i === 0 && props.customerName ? props.customerName : ''))
}

const preview = computed(() => (chosen.value ? templatePreview(chosen.value, values.value) : ''))
const ready = computed(() => !!chosen.value && values.value.every(v => v.trim()) && !sending.value)
const tier = computed(() => templateCostTier(chosen.value?.category ?? 'utility'))

async function submit() {
  if (!ready.value || !chosen.value) return
  sending.value = true
  failed.value = null
  try {
    await props.send(chosen.value, values.value.map(v => v.trim()))
    emit('close')
  } catch (err) {
    failed.value = err instanceof WhatsAppError ? err.code : 'network'
  } finally {
    sending.value = false
  }
}
</script>

<template>
  <AppModal :open="open" :title="t('whatsapp.template.title')" size="md" @update:open="(v: boolean) => { if (!v) emit('close') }">
    <div class="space-y-4 text-sm">
      <p class="flex gap-2 rounded-md border border-amber-500/40 bg-amber-500/10 p-3 text-amber-900 dark:text-amber-200" role="note">
        <IconAlertTriangle class="mt-0.5 size-4 shrink-0" />
        <span>{{ t(`whatsapp.template.cost.${tier}`) }}</span>
      </p>

      <div v-if="!list && !failed" class="flex justify-center py-6"><IconLoader2 class="size-5 animate-spin text-muted-foreground" /></div>
      <template v-else-if="list">
        <p v-if="!list.length" class="text-muted-foreground">{{ t('whatsapp.template.none') }}</p>
        <div v-else class="flex flex-wrap gap-2" role="radiogroup" :aria-label="t('whatsapp.template.choose')">
          <button
            v-for="x in list" :key="`${x.name}/${x.language}`" type="button" role="radio" :aria-checked="chosen === x"
            :disabled="!x.supported" :title="x.supported ? undefined : t('whatsapp.template.unsupported')"
            class="rounded-md border px-3 py-1.5 text-xs font-medium disabled:opacity-40"
            :class="chosen === x ? 'border-primary bg-primary/10' : 'hover:bg-muted'" @click="pick(x)"
          >
            {{ x.name }} <span class="text-muted-foreground">· {{ x.language }} · {{ t(`whatsapp.template.category.${templateCostTier(x.category)}`) }}</span>
          </button>
        </div>

        <template v-if="chosen">
          <label v-for="(p, i) in chosen.params" :key="p" class="block">
            <span class="text-xs text-muted-foreground">{{ t('whatsapp.template.value', { name: p }) }}</span>
            <input v-model="values[i]" maxlength="1024" class="mt-1 h-9 w-full rounded-md border bg-background px-3">
          </label>
          <div>
            <p class="mb-1 text-xs text-muted-foreground">{{ t('whatsapp.template.preview') }}</p>
            <p class="whitespace-pre-wrap rounded-lg bg-emerald-50 p-3 [overflow-wrap:anywhere] dark:bg-emerald-950/40">{{ preview }}</p>
            <p v-if="chosen.buttons.length" class="mt-1 text-xs text-muted-foreground">{{ chosen.buttons.join(' · ') }}</p>
          </div>
        </template>
      </template>

      <p v-if="failed" class="text-destructive" role="alert">{{ t(`whatsapp.template.errors.${failed}`, t('whatsapp.template.errors.other')) }}</p>

      <div class="flex justify-end gap-2">
        <button type="button" class="h-9 rounded-md border px-3 font-medium hover:bg-muted" @click="emit('close')">{{ t('common.cancel') }}</button>
        <button type="button" class="h-9 rounded-md bg-primary px-3 font-medium text-primary-foreground disabled:opacity-50" :disabled="!ready" @click="submit">
          {{ t('whatsapp.template.send') }}
        </button>
      </div>
    </div>
  </AppModal>
</template>
