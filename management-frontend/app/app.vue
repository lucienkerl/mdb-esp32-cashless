<script setup lang="ts">
// <html lang> follows the UI language: screen readers pick the right voice and
// browsers stop offering to "translate" a page that is already in the reader's language.
const { locale } = useI18n()
useHead({ htmlAttrs: { lang: locale } })
</script>

<template>
  <EnvironmentBanner />
  <NuxtLayout>
    <NuxtPage />
  </NuxtLayout>
</template>
