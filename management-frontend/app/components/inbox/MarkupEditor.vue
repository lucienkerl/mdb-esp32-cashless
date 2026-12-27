<script setup lang="ts">
import { IconArrowBackUp, IconArrowUpRight, IconCircle, IconLoader2, IconScribble, IconSend, IconX } from '@tabler/icons-vue'
import { computed, nextTick, onMounted, onUnmounted, ref, shallowRef, watch } from 'vue'
import { drawMarkup, fitSize, isMark, MARKUP_COLOR_NAMES, MARKUP_COLORS, MARKUP_TOOLS, type MarkupStroke, type MarkupTool } from '~/lib/markup'
import { MAX_CAPTION } from '~/lib/whatsapp'

/** Draw on a picture and send it back as an answer to it. */
const props = defineProps<{ url: string }>()
const emit = defineEmits<{ close: [], send: [file: File, caption: string] }>()
const { t } = useI18n()

const picture = shallowRef<HTMLImageElement | null>(null)
const failed = ref(false)
const strokes = ref<MarkupStroke[]>([])
const current = ref<MarkupStroke | null>(null)
const tool = ref<MarkupTool>('pen')
const color = ref(0)
const caption = ref('')
const sending = ref(false)
const canvas = ref<HTMLCanvasElement | null>(null)
const area = ref<HTMLElement | null>(null)
const size = ref({ width: 0, height: 0 })
const toolIcons = { pen: IconScribble, arrow: IconArrowUpRight, circle: IconCircle }
const canSend = computed(() => strokes.value.length > 0 && !sending.value && caption.value.trim().length <= MAX_CAPTION)

let objectUrl: string | null = null
async function load() {
  failed.value = false
  try {
    // Through a blob, so the canvas may be read back for sending.
    const blob = await (await fetch(props.url)).blob()
    objectUrl = URL.createObjectURL(blob)
    const img = new Image()
    img.src = objectUrl
    await img.decode()
    picture.value = img
    await nextTick()
    layout()
  } catch {
    failed.value = true
  }
}

/** The picture as large as fits, at the screen's own pixel density. */
function layout() {
  const img = picture.value
  const box = area.value
  if (!img || !box || !canvas.value) return
  const scale = Math.min(box.clientWidth / img.naturalWidth, box.clientHeight / img.naturalHeight)
  size.value = { width: Math.floor(img.naturalWidth * scale), height: Math.floor(img.naturalHeight * scale) }
  const ratio = window.devicePixelRatio || 1
  canvas.value.width = size.value.width * ratio
  canvas.value.height = size.value.height * ratio
  paint()
}

function paint() {
  const ctx = canvas.value?.getContext('2d')
  const img = picture.value
  if (!ctx || !img || !canvas.value) return
  const { width, height } = canvas.value
  ctx.drawImage(img, 0, 0, width, height)
  drawMarkup(ctx, current.value ? [...strokes.value, current.value] : strokes.value, width, height)
}
watch([strokes, current], paint, { deep: true })

function at(e: PointerEvent) {
  const rect = canvas.value!.getBoundingClientRect()
  return {
    x: Math.min(1, Math.max(0, (e.clientX - rect.left) / rect.width)),
    y: Math.min(1, Math.max(0, (e.clientY - rect.top) / rect.height)),
  }
}
function down(e: PointerEvent) {
  if (current.value) return
  canvas.value?.setPointerCapture?.(e.pointerId)
  current.value = { tool: tool.value, color: color.value, points: [at(e)] }
}
function move(e: PointerEvent) {
  const c = current.value
  if (!c) return
  const p = at(e)
  if (c.tool === 'pen') c.points.push(p)
  else c.points = [c.points[0]!, p]
}
function up() {
  const c = current.value
  if (c && isMark(c)) strokes.value.push(c)
  current.value = null
}

function close() {
  if (strokes.value.length && !confirm(t('whatsapp.markup.discard'))) return
  emit('close')
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') close()
  else if ((e.metaKey || e.ctrlKey) && e.key === 'z') { e.preventDefault(); strokes.value.pop() }
}

async function send() {
  const img = picture.value
  if (!img || !canSend.value) return
  sending.value = true
  try {
    const { width, height } = fitSize(img.naturalWidth, img.naturalHeight)
    const out = document.createElement('canvas')
    out.width = width
    out.height = height
    const ctx = out.getContext('2d')!
    // JPEG has no transparency: a sticker-like picture goes on white.
    ctx.fillStyle = '#fff'
    ctx.fillRect(0, 0, width, height)
    ctx.drawImage(img, 0, 0, width, height)
    drawMarkup(ctx, strokes.value, width, height)
    const blob = await new Promise<Blob | null>(resolve => out.toBlob(resolve, 'image/jpeg', 0.85))
    if (!blob) throw new Error('render')
    emit('send', new File([blob], 'drawing.jpg', { type: 'image/jpeg' }), caption.value.trim())
  } catch {
    failed.value = true
  } finally {
    sending.value = false
  }
}

let resized: ResizeObserver | null = null
onMounted(() => {
  load()
  window.addEventListener('keydown', onKey)
  if (area.value) { resized = new ResizeObserver(layout); resized.observe(area.value) }
})
onUnmounted(() => {
  window.removeEventListener('keydown', onKey)
  resized?.disconnect()
  if (objectUrl) URL.revokeObjectURL(objectUrl)
})
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[90] flex flex-col bg-black text-white" role="dialog" aria-modal="true" :aria-label="t('whatsapp.markup.title')" data-testid="markup-editor">
      <div class="flex items-center gap-2 px-2 pt-[max(0.5rem,env(safe-area-inset-top))] pb-2">
        <button type="button" class="flex size-11 items-center justify-center rounded-full hover:bg-white/15" :aria-label="t('common.cancel')" @click="close">
          <IconX class="size-6" />
        </button>
        <h2 class="flex-1 font-medium">{{ t('whatsapp.markup.title') }}</h2>
        <button
          type="button" class="flex size-11 items-center justify-center rounded-full hover:bg-white/15 disabled:opacity-30"
          :disabled="!strokes.length" :aria-label="t('whatsapp.markup.undo')" :title="t('whatsapp.markup.undo')" @click="strokes.pop()"
        >
          <IconArrowBackUp class="size-6" />
        </button>
      </div>

      <div ref="area" class="flex min-h-0 flex-1 items-center justify-center py-2">
        <canvas
          v-show="picture" ref="canvas" class="touch-none select-none" data-testid="markup-canvas"
          :style="{ width: `${size.width}px`, height: `${size.height}px` }" :aria-label="t('whatsapp.markup.canvas')" role="img"
          @pointerdown="down" @pointermove="move" @pointerup="up" @pointercancel="up"
        />
        <p v-if="failed" class="text-sm">{{ t('whatsapp.mediaFailed') }}</p>
        <IconLoader2 v-else-if="!picture" class="size-8 animate-spin" />
      </div>

      <div v-if="picture" class="flex flex-col gap-2.5 bg-black/70 px-3 pt-2.5 pb-[max(0.75rem,env(safe-area-inset-bottom))]">
        <div class="mx-auto flex w-full max-w-2xl items-center gap-1.5">
          <button
            v-for="x in MARKUP_TOOLS" :key="x" type="button"
            class="flex size-10 items-center justify-center rounded-full" :class="tool === x ? 'bg-white text-black' : 'bg-white/15'"
            :aria-label="t(`whatsapp.markup.tools.${x}`)" :title="t(`whatsapp.markup.tools.${x}`)" :aria-pressed="tool === x" @click="tool = x"
          >
            <component :is="toolIcons[x]" class="size-5" />
          </button>
          <span class="flex-1" />
          <button
            v-for="(c, i) in MARKUP_COLORS" :key="c" type="button"
            class="flex size-8 items-center justify-center rounded-full border-2" :class="color === i ? 'border-white' : 'border-transparent'"
            :aria-label="t(`whatsapp.markup.colors.${MARKUP_COLOR_NAMES[i]}`)" :aria-pressed="color === i" @click="color = i"
          >
            <span class="size-6 rounded-full border border-white/60" :style="{ background: c }" />
          </button>
        </div>
        <form class="mx-auto flex w-full max-w-2xl items-center gap-2" @submit.prevent="send">
          <input
            v-model="caption" type="text" :placeholder="t('whatsapp.captionPlaceholder')" :maxlength="MAX_CAPTION"
            class="h-11 min-w-0 flex-1 rounded-full border border-white/30 bg-transparent px-4 text-sm placeholder:text-white/50 focus:border-white/70 focus:outline-none"
          >
          <button
            type="submit" class="flex size-11 shrink-0 items-center justify-center rounded-full bg-emerald-600 text-white disabled:bg-white/20"
            :disabled="!canSend" :aria-label="t('whatsapp.send')" data-testid="markup-send"
          >
            <IconLoader2 v-if="sending" class="size-5 animate-spin" /><IconSend v-else class="size-5" />
          </button>
        </form>
      </div>
    </div>
  </Teleport>
</template>
