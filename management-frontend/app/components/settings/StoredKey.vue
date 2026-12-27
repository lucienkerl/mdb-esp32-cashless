<script setup lang="ts">
import { IconEye, IconEyeOff } from '@tabler/icons-vue'

// One stored key: the masked hint, and the full key once an admin asks for it.
// It is fetched on that click only, so opening Settings never loads it.
const props = defineProps<{ name: string, masked: string, label?: string }>()

const { t } = useI18n()
const supabase = useSupabaseClient()
const full = ref('')
const loading = ref(false)
const error = ref('')

async function toggle() {
  error.value = ''
  if (full.value) {
    full.value = ''
    return
  }
  loading.value = true
  const { data, error: err } = await (supabase as any).rpc('get_company_key', { p_name: props.name })
  loading.value = false
  if (err) error.value = err.message
  else full.value = data ?? ''
}

// The key was replaced or removed: never keep showing the old one.
watch(() => props.masked, () => { full.value = '' })
</script>

<template>
  <div>
    <div class="flex items-start gap-2">
      <p class="min-w-0 text-xs font-mono text-muted-foreground" :class="full ? 'select-all break-all' : 'truncate'">
        <span v-if="label" class="select-none">{{ label }}: </span>{{ full || masked }}
      </p>
      <button
        type="button"
        :disabled="loading"
        :aria-label="full ? t('settings.hideKey') : t('settings.showKey')"
        :title="full ? t('settings.hideKey') : t('settings.showKey')"
        class="shrink-0 text-muted-foreground hover:text-foreground disabled:opacity-50"
        @click="toggle"
      >
        <IconEyeOff v-if="full" class="size-3.5" />
        <IconEye v-else class="size-3.5" />
      </button>
    </div>
    <p v-if="error" class="text-xs text-destructive">{{ error }}</p>
  </div>
</template>
