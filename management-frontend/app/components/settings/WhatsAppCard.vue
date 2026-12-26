<script setup lang="ts">
import { IconAlertTriangle, IconBrandWhatsapp, IconCopy } from '@tabler/icons-vue'
import { computed, reactive, ref, watch } from 'vue'
import { Switch } from '~/components/ui/switch'
import { formatDateTime, timeAgo } from '~/lib/utils'
import { callWhatsApp, type WhatsAppError } from '~/composables/useWhatsAppInbox'

interface Channel {
  id: string
  phone_number_id: string
  waba_id: string
  display_phone_number: string | null
  verified_name: string | null
  enabled: boolean
  retention_days: number
  send_read_receipts: boolean
  push_preview: boolean
  auto_assign_machine: boolean
  last_webhook_at: string | null
  has_credentials: boolean
  token_expires_at: string | null
  webhook_url: string
  verify_token: string | null
}

const FLAGS = ['send_read_receipts', 'push_preview', 'auto_assign_machine'] as const
/** Service messages Meta does not charge per month and number. */
const FREE_MESSAGES = 1000

const { t, te } = useI18n()
const supabase = useSupabaseClient() as any
const { organization, role } = useOrganization()
const inbox = useWhatsAppInbox()

const available = ref(false)
const channel = ref<Channel | null>(null)
const editing = ref(false)
const busy = ref('')
const error = ref('')
const detail = ref('')
const success = ref('')
const sent = ref<number | null>(null)
const form = reactive({ phone_number_id: '', waba_id: '', access_token: '', app_secret: '', token_expires: '' })
const retention = ref(365)

const expiresInDays = computed(() => {
  const at = channel.value?.token_expires_at
  return at ? Math.ceil((Date.parse(at) - Date.now()) / 86_400_000) : null
})

function show(next: Channel | null) {
  channel.value = next
  editing.value = !next
  retention.value = next?.retention_days ?? 365
  Object.assign(form, {
    phone_number_id: next?.phone_number_id ?? '', waba_id: next?.waba_id ?? '', access_token: '', app_secret: '',
    token_expires: next?.token_expires_at?.slice(0, 10) ?? '',
  })
}

async function load() {
  try {
    const answer = await callWhatsApp<{ available: boolean, channel: Channel | null }>(supabase, 'whatsapp-channel')
    available.value = answer.available
    show(answer.channel)
    if (answer.channel) {
      const { data } = await supabase.rpc('whatsapp_month_usage')
      sent.value = (data ?? []).reduce((n: number, row: any) => n + Number(row.sent), 0)
    }
  } catch {
    // Function not deployed or unreachable: no card rather than a broken one.
    available.value = false
  }
}

async function run(what: string, body: Record<string, unknown>, done: string) {
  if (busy.value) return
  busy.value = what
  error.value = detail.value = success.value = ''
  try {
    const answer = await callWhatsApp<{ channel?: Channel }>(supabase, 'whatsapp-channel', body)
    if (answer.channel) {
      show(answer.channel)
      inbox.refresh()
    }
    success.value = t(done)
  } catch (err) {
    const code = (err as WhatsAppError).code
    error.value = te(`settings.whatsapp.errors.${code}`) ? t(`settings.whatsapp.errors.${code}`) : t('whatsapp.actionFailed')
    detail.value = (err as WhatsAppError).detail ?? ''
  } finally {
    busy.value = ''
  }
}

const saveCredentials = () => run('save', {
  action: 'save',
  phone_number_id: form.phone_number_id.trim(),
  waba_id: form.waba_id.trim(),
  ...(form.access_token.trim() ? { access_token: form.access_token.trim() } : {}),
  ...(form.app_secret.trim() ? { app_secret: form.app_secret.trim() } : {}),
  token_expires_at: form.token_expires || null,
}, 'settings.whatsapp.saved')

const saveOption = (patch: Record<string, unknown>) => run('option', { action: 'save', ...patch }, 'settings.whatsapp.saved')
function saveRetention() {
  if (retention.value !== channel.value?.retention_days) saveOption({ retention_days: retention.value })
}

const copied = ref('')
async function copy(value: string) {
  try {
    await navigator.clipboard.writeText(value)
    copied.value = value
    setTimeout(() => { copied.value = '' }, 2000)
  } catch { /* plain HTTP: the text can still be selected */ }
}

watch(() => organization.value?.id, (id) => {
  if (import.meta.client && id && role.value === 'admin') load()
}, { immediate: true })

const inputClass = 'flex h-9 w-full rounded-md border border-input bg-background px-3 py-1 text-sm shadow-sm focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring'
</script>

<template>
  <div v-if="available" class="rounded-xl border bg-card p-6 shadow-sm">
    <div class="mb-5 flex items-start gap-2">
      <IconBrandWhatsapp class="mt-1 size-5 shrink-0 text-primary" />
      <div class="min-w-0 flex-1">
        <h2 class="text-lg font-semibold">{{ t('settings.whatsapp.title') }}</h2>
        <p class="text-sm text-muted-foreground">{{ t('settings.whatsapp.description') }}</p>
      </div>
      <Switch
        v-if="channel" :checked="channel.enabled" :disabled="!!busy" :aria-label="t('settings.whatsapp.enabled')"
        @update:checked="saveOption({ enabled: $event })"
      />
    </div>

    <div v-if="channel" class="mb-5 space-y-4">
      <dl class="grid gap-x-6 gap-y-2 text-sm sm:grid-cols-2">
        <div>
          <dt class="text-xs text-muted-foreground">{{ t('settings.whatsapp.number') }}</dt>
          <dd class="font-medium">{{ channel.display_phone_number ?? '–' }}<span v-if="channel.verified_name" class="font-normal text-muted-foreground"> · {{ channel.verified_name }}</span></dd>
        </div>
        <div>
          <dt class="text-xs text-muted-foreground">{{ t('settings.whatsapp.lastWebhook') }}</dt>
          <dd :title="channel.last_webhook_at ? formatDateTime(channel.last_webhook_at) : undefined">
            {{ channel.last_webhook_at ? timeAgo(channel.last_webhook_at, t) : t('settings.whatsapp.never') }}
          </dd>
        </div>
        <div v-if="sent !== null">
          <dt class="text-xs text-muted-foreground">{{ t('settings.whatsapp.usage') }}</dt>
          <dd :class="sent > FREE_MESSAGES * 0.8 && 'text-amber-700 dark:text-amber-400'">{{ t('settings.whatsapp.usageValue', { sent, free: FREE_MESSAGES }) }}</dd>
        </div>
      </dl>

      <p v-if="expiresInDays !== null && expiresInDays <= 14" class="flex items-start gap-2 rounded-lg bg-amber-500/10 px-3 py-2 text-sm text-amber-800 dark:text-amber-300" role="alert">
        <IconAlertTriangle class="mt-0.5 size-4 shrink-0" />
        {{ expiresInDays > 0 ? t('settings.whatsapp.tokenExpires', { n: expiresInDays }) : t('settings.whatsapp.tokenExpired') }}
      </p>

      <div class="rounded-lg border bg-muted/50 p-3 text-sm">
        <p class="mb-2 font-medium">{{ t('settings.whatsapp.webhookTitle') }}</p>
        <p class="mb-3 text-xs text-muted-foreground">{{ t('settings.whatsapp.webhookHelp') }}</p>
        <div v-for="[label, value] in [[t('settings.whatsapp.webhookUrl'), channel.webhook_url], [t('settings.whatsapp.verifyToken'), channel.verify_token ?? '']]" :key="label" class="mb-2">
          <p class="text-xs text-muted-foreground">{{ label }}</p>
          <div class="flex items-center gap-2">
            <code class="min-w-0 flex-1 select-all break-all text-xs">{{ value }}</code>
            <button type="button" class="flex size-8 shrink-0 items-center justify-center rounded-md text-muted-foreground hover:bg-muted" :aria-label="t('settings.whatsapp.copy', { what: label })" @click="copy(value!)">
              <span v-if="copied === value" class="text-xs">✓</span><IconCopy v-else class="size-4" />
            </button>
          </div>
        </div>
        <p v-if="!channel.webhook_url.startsWith('https://')" class="mb-2 text-xs text-amber-700 dark:text-amber-400">{{ t('settings.whatsapp.webhookHttps') }}</p>
        <div class="flex flex-wrap gap-2">
          <button type="button" :disabled="!!busy" class="h-8 rounded-md border bg-background px-3 text-xs font-medium hover:bg-muted disabled:opacity-50" @click="run('subscribe', { action: 'subscribe' }, 'settings.whatsapp.subscribed')">
            {{ t('settings.whatsapp.subscribe') }}
          </button>
          <button type="button" :disabled="!!busy" class="h-8 rounded-md border bg-background px-3 text-xs font-medium hover:bg-muted disabled:opacity-50" @click="run('test', { action: 'test' }, 'settings.whatsapp.testOk')">
            {{ t('settings.whatsapp.test') }}
          </button>
        </div>
      </div>

      <div class="space-y-3">
        <div v-for="flag in FLAGS" :key="flag" class="flex items-start justify-between gap-4">
          <div>
            <p class="text-sm font-medium">{{ t(`settings.whatsapp.${flag}`) }}</p>
            <p class="text-xs text-muted-foreground">{{ t(`settings.whatsapp.${flag}_help`) }}</p>
          </div>
          <Switch :checked="channel[flag]" :disabled="!!busy" :aria-label="t(`settings.whatsapp.${flag}`)" @update:checked="saveOption({ [flag]: $event })" />
        </div>
        <div class="flex items-start justify-between gap-4">
          <label for="wa-retention">
            <span class="block text-sm font-medium">{{ t('settings.whatsapp.retention') }}</span>
            <span class="block text-xs text-muted-foreground">{{ t('settings.whatsapp.retention_help') }}</span>
          </label>
          <select id="wa-retention" v-model.number="retention" :disabled="!!busy" class="h-9 shrink-0 rounded-md border border-input bg-background px-2 text-sm" @change="saveRetention">
            <option v-for="d in [...new Set([30, 90, 180, 365, 730, 1825, channel.retention_days])].sort((a, b) => a - b)" :key="d" :value="d">{{ t('settings.whatsapp.days', { n: d }) }}</option>
          </select>
        </div>
      </div>
    </div>

    <form v-if="editing" class="space-y-3" autocomplete="off" @submit.prevent="saveCredentials">
      <ol v-if="!channel" class="list-decimal space-y-1 pl-5 text-sm text-muted-foreground">
        <li v-for="n in 3" :key="n">{{ t(`settings.whatsapp.step${n}`) }}</li>
      </ol>
      <div class="grid gap-3 sm:grid-cols-2">
        <label class="space-y-1 text-sm font-medium">{{ t('settings.whatsapp.phoneNumberId') }}
          <input v-model="form.phone_number_id" name="wa-phone-number-id" inputmode="numeric" required :class="inputClass">
        </label>
        <label class="space-y-1 text-sm font-medium">{{ t('settings.whatsapp.wabaId') }}
          <input v-model="form.waba_id" name="wa-waba-id" inputmode="numeric" required :class="inputClass">
        </label>
        <label class="space-y-1 text-sm font-medium">{{ t('settings.whatsapp.accessToken') }}
          <input v-model="form.access_token" name="wa-access-token" type="password" autocomplete="new-password" :required="!channel" :placeholder="channel ? t('settings.whatsapp.keep') : ''" :class="inputClass">
        </label>
        <label class="space-y-1 text-sm font-medium">{{ t('settings.whatsapp.appSecret') }}
          <input v-model="form.app_secret" name="wa-app-secret" type="password" autocomplete="new-password" :required="!channel" :placeholder="channel ? t('settings.whatsapp.keep') : ''" :class="inputClass">
        </label>
        <label class="space-y-1 text-sm font-medium">{{ t('settings.whatsapp.tokenDate') }}
          <input v-model="form.token_expires" name="wa-token-expires" type="date" :class="inputClass">
        </label>
      </div>
      <div class="flex gap-2">
        <button type="submit" :disabled="!!busy" class="inline-flex h-9 items-center rounded-md bg-primary px-4 text-sm font-medium text-primary-foreground shadow hover:bg-primary/90 disabled:opacity-50">
          {{ busy === 'save' ? t('settings.whatsapp.checking') : t('settings.whatsapp.checkAndSave') }}
        </button>
        <button v-if="channel" type="button" class="h-9 rounded-md border px-4 text-sm hover:bg-muted" @click="show(channel)">{{ t('common.cancel') }}</button>
      </div>
    </form>
    <button v-else type="button" class="h-9 rounded-md border px-4 text-sm font-medium hover:bg-muted" @click="editing = true">{{ t('settings.whatsapp.edit') }}</button>

    <p v-if="error" class="mt-3 text-sm text-destructive" role="alert">{{ error }}<span v-if="detail" class="block text-xs opacity-80">Meta: {{ detail }}</span></p>
    <p v-if="success" class="mt-3 text-sm text-green-600" role="status">{{ success }}</p>
  </div>
</template>
