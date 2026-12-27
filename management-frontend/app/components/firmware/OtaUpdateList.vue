<script setup lang="ts">
import { timeAgo, formatDateTime } from '@/lib/utils'
import { isOtaProblem, otaUpdateState, type OtaUpdate, type OtaUpdateState } from '@/lib/otaUpdates'

const props = defineProps<{ deviceNames: Map<string, string> }>()

const { t } = useI18n()
const { updates, fetchUpdates, subscribe } = useOtaUpdates()

// Moves "in progress" on to "no response" while the page stays open.
const now = ref(Date.now())
let timer: ReturnType<typeof setInterval> | undefined
let unsubscribe: (() => unknown) | undefined

onMounted(() => {
  timer = setInterval(() => { now.value = Date.now() }, 30_000)
  unsubscribe = subscribe()
  void fetchUpdates()
})
onUnmounted(() => {
  clearInterval(timer)
  unsubscribe?.()
})

const badgeClass: Record<OtaUpdateState, string> = {
  inProgress: 'bg-blue-100 text-blue-700 dark:bg-blue-900/30 dark:text-blue-300',
  noResponse: 'bg-amber-100 text-amber-700 dark:bg-amber-900/30 dark:text-amber-300',
  installed: 'bg-green-100 text-green-700 dark:bg-green-900/30 dark:text-green-300',
  failed: 'bg-red-100 text-red-700 dark:bg-red-900/30 dark:text-red-300',
  rolledBack: 'bg-red-100 text-red-700 dark:bg-red-900/30 dark:text-red-300',
  unknown: 'bg-gray-100 text-gray-600 dark:bg-gray-800 dark:text-gray-400',
}

function deviceName(u: OtaUpdate) {
  return props.deviceNames.get(u.embedded_id) ?? u.embeddeds?.name ?? (u.embeddeds?.subdomain != null ? `#${u.embeddeds.subdomain}` : '—')
}

const rows = computed(() => updates.value.map((u) => {
  const state = otaUpdateState(u, now.value)
  return {
    id: u.id,
    device: deviceName(u),
    version: u.firmware_versions?.version_label ?? '—',
    at: u.created_at,
    state,
    hint: state === 'installed' || state === 'unknown' ? null : t(`firmware.updates.${state}Hint`),
    running: isOtaProblem(state) && u.running_version
      ? t('firmware.updates.running', { version: u.running_version })
      : null,
  }
}))
</script>

<template>
  <section v-if="rows.length" class="flex flex-col gap-2 pt-4">
    <h2 class="text-lg font-semibold">{{ t('firmware.updates.title') }}</h2>
    <ul class="divide-y rounded-md border text-sm">
      <li v-for="row in rows" :key="row.id" class="flex flex-col gap-1 px-4 py-3">
        <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
          <span class="font-medium">{{ row.device }}</span>
          <span class="font-mono text-xs break-all">{{ row.version }}</span>
          <span class="inline-flex items-center rounded-full px-2 py-0.5 text-xs font-medium" :class="badgeClass[row.state]">
            {{ t(`firmware.updates.${row.state}`) }}
          </span>
          <span class="ml-auto text-xs text-muted-foreground" :title="formatDateTime(row.at)">{{ timeAgo(row.at, t) }}</span>
        </div>
        <p v-if="row.hint" class="text-xs text-muted-foreground">
          {{ row.hint }}
          <span v-if="row.running" class="font-medium text-foreground">{{ row.running }}</span>
        </p>
      </li>
    </ul>
  </section>
</template>
