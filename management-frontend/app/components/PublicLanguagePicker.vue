<script setup lang="ts">
/**
 * Language picker for the public machine pages (/m/...). Visitors land in
 * their browser's language (Accept-Language / navigator, see the i18n
 * `detectBrowserLanguage` config); this lets them switch by hand. The choice
 * is kept in the i18n cookie. Anonymous visitors, so nothing is written to
 * the database (unlike the app's LanguageSwitcher).
 */
const { locale, locales, setLocale } = useI18n()

const options = computed(() => (locales.value as { code: string; name: string }[]))
</script>

<template>
  <nav class="flex flex-wrap items-center justify-center gap-1" :aria-label="$t('publicStorefront.language')">
    <button
      v-for="loc in options"
      :key="loc.code"
      type="button"
      :lang="loc.code"
      :aria-current="loc.code === locale ? 'true' : undefined"
      class="rounded-md px-2 py-1 text-xs transition-colors"
      :class="loc.code === locale ? 'bg-muted font-medium text-foreground' : 'text-muted-foreground hover:bg-muted'"
      @click="setLocale(loc.code)"
    >
      {{ loc.name }}
    </button>
  </nav>
</template>
