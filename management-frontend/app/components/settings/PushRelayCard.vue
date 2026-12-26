<script setup lang="ts">
import { IconDeviceMobileMessage, IconLoader2, IconRefresh } from '@tabler/icons-vue'

// How this server reaches the iOS/Android apps: own Apple/Firebase keys, the
// VMflow Push Relay, or not at all. Read-only apart from "check again"; the
// relay is set up on the server with `bash push-relay.sh register`
// (docs/push-relay.md). Edge function: push-relay-status.
interface RelayServerStatus {
  status: 'pending' | 'active' | 'blocked'
  pending_reason: string | null
  block_reason: string | null
  limits: { per_day: number }
  usage: { day: number }
  devices: number
}
interface PushRelayStatus {
  mode: 'own_keys' | 'relay' | 'relay_unregistered' | 'none'
  own: { ios: boolean; android: boolean }
  relay: { url: string; server_id: string | null; devices_here: number; status?: RelayServerStatus | null; error?: string | null } | null
}

const { t } = useI18n()
const supabase = useSupabaseClient()
const { role } = useOrganization()

const state = ref<PushRelayStatus | null>(null)
const loading = ref(false)
const error = ref('')

async function load(action?: 'verify') {
  loading.value = true
  error.value = ''
  try {
    const { data, error: fnError } = await supabase.functions.invoke('push-relay-status', {
      method: action ? 'POST' : 'GET',
      ...(action ? { body: { action } } : {}),
    })
    if (fnError) throw fnError
    state.value = data as PushRelayStatus
  } catch {
    error.value = t('settings.pushRelayLoadError')
  } finally {
    loading.value = false
  }
}

const relayStatus = computed(() => state.value?.relay?.status ?? null)

const headline = computed(() => {
  const s = state.value
  if (!s) return ''
  if (s.mode === 'own_keys') return t('settings.pushRelayOwnKeys')
  if (s.mode === 'none') return t('settings.pushRelayNone')
  if (s.mode === 'relay_unregistered') return t('settings.pushRelayUnregistered')
  if (s.relay?.error) return t('settings.pushRelayError')
  if (relayStatus.value?.status === 'pending') return t('settings.pushRelayPending')
  if (relayStatus.value?.status === 'blocked') return t('settings.pushRelayBlocked')
  return t('settings.pushRelayActive')
})

const tone = computed(() => {
  const s = state.value
  if (!s) return 'muted'
  if (s.mode === 'own_keys') return 'ok'
  if (s.mode === 'none' || s.mode === 'relay_unregistered' || s.relay?.error) return 'warn'
  if (relayStatus.value?.status === 'active') return 'ok'
  return relayStatus.value?.status === 'blocked' ? 'bad' : 'warn'
})

const reason = computed(() => relayStatus.value?.pending_reason || relayStatus.value?.block_reason || state.value?.relay?.error || '')

watch(role, (r) => {
  if (import.meta.client && r === 'admin') load()
}, { immediate: true })
</script>

<template>
  <div class="rounded-xl border bg-card p-6 shadow-sm">
    <div class="mb-5 flex items-center gap-2">
      <IconDeviceMobileMessage class="size-5 text-primary" />
      <div>
        <h2 class="text-lg font-semibold">{{ t('settings.pushRelayTitle') }}</h2>
        <p class="text-sm text-muted-foreground">{{ t('settings.pushRelayDescription') }}</p>
      </div>
    </div>

    <div v-if="loading && !state" class="flex items-center gap-2 text-sm text-muted-foreground">
      <IconLoader2 class="size-4 animate-spin" />
    </div>
    <p v-else-if="error" class="text-sm text-destructive">{{ error }}</p>

    <div v-else-if="state" class="space-y-3 text-sm">
      <div class="flex items-center gap-2">
        <span
          class="size-2.5 shrink-0 rounded-full"
          :class="{
            'bg-emerald-500': tone === 'ok',
            'bg-amber-500': tone === 'warn',
            'bg-red-500': tone === 'bad',
            'bg-muted-foreground': tone === 'muted',
          }"
        />
        <span class="font-medium">{{ headline }}</span>
      </div>

      <p v-if="state.mode === 'own_keys'" class="text-muted-foreground">{{ t('settings.pushRelayOwnKeysHint') }}</p>

      <template v-else-if="state.mode === 'relay' && relayStatus?.status === 'active'">
        <p class="text-muted-foreground">{{ t('settings.pushRelayActiveHint') }}</p>
        <p class="text-muted-foreground">
          {{ t('settings.pushRelayUsage', { used: relayStatus.usage.day, limit: relayStatus.limits.per_day, devices: relayStatus.devices }) }}
        </p>
      </template>

      <p v-if="reason" class="text-muted-foreground">{{ t('settings.pushRelayReason', { reason }) }}</p>

      <template v-if="state.mode === 'none' || state.mode === 'relay_unregistered'">
        <p class="text-muted-foreground">{{ t('settings.pushRelayNoneHint') }}</p>
        <code class="block rounded-md bg-muted px-3 py-2 font-mono text-xs">cd Docker &amp;&amp; bash push-relay.sh register</code>
        <p class="text-xs text-muted-foreground">{{ t('settings.pushRelayDocs') }}</p>
      </template>

      <p v-if="state.relay?.server_id" class="text-xs text-muted-foreground">
        {{ state.relay.url }} · {{ state.relay.server_id }}
      </p>

      <button
        v-if="state.mode === 'relay' && relayStatus?.status !== 'active'"
        type="button"
        class="inline-flex h-9 items-center gap-2 rounded-md border px-4 text-sm font-medium shadow-sm transition-colors hover:bg-accent disabled:opacity-50"
        :disabled="loading"
        @click="load('verify')"
      >
        <IconLoader2 v-if="loading" class="size-4 animate-spin" />
        <IconRefresh v-else class="size-4" />
        {{ t('settings.pushRelayRetry') }}
      </button>
    </div>
  </div>
</template>
