import type { Ref } from 'vue'
import { PRESENCE_BEAT_MS, TYPING_BEAT_MS, TYPING_IDLE_MS, type Presence } from '~/lib/whatsapp'

/**
 * Who in the team has which chat open or is typing. A hint, so failures stay
 * silent; what really prevents a second reply is `seen_message_id` on sending.
 */
export function useWhatsAppPresence(conversationId: Ref<string | null>) {
  const supabase = useSupabaseClient() as any
  const { organization } = useOrganization()

  const list = ref<Presence[]>([])
  const now = ref(Date.now())
  let state: 'viewing' | 'typing' = 'viewing'
  let lastTyping = 0
  let idle: ReturnType<typeof setTimeout> | undefined

  function put(p: Presence) {
    list.value = [...list.value.filter(x => x.conversation_id !== p.conversation_id || x.user_id !== p.user_id), p]
    now.value = Date.now()
  }

  async function report(id: string | null, next: 'viewing' | 'typing' | 'left' | null) {
    try {
      const { data, error } = await supabase.rpc('whatsapp_presence_update', { p_conversation_id: id, p_state: id ? next : null })
      if (error) return
      const at = Date.now()
      // Complete picture of everybody else: also drops those we missed leaving.
      list.value = data.map(({ age_ms, ...p }: any) => ({ ...p, at: at - age_ms }))
      now.value = at
    } catch { /* offline */ }
  }
  const beat = () => { if (document.visibilityState === 'visible') report(conversationId.value, state) }

  function setTyping(active: boolean) {
    clearTimeout(idle)
    if (!active) {
      if (state === 'typing') {
        state = 'viewing'
        beat()
      }
      return
    }
    idle = setTimeout(() => setTyping(false), TYPING_IDLE_MS)
    if (state === 'typing' && Date.now() - lastTyping < TYPING_BEAT_MS) return
    state = 'typing'
    lastTyping = Date.now()
    beat()
  }

  // The chat we last told the server about. Leaving goes by this, not by the
  // route: when the app navigates to another page, Nuxt hands the old page its
  // route from mount time, so the id reads null (or stale) before unmount and
  // a pending watcher never runs — the chat stayed "open" for the others.
  let current: string | null = null
  const enter = (id: string | null) => {
    if (current && current !== id) report(current, 'left')
    current = id
  }

  watch(conversationId, (id) => {
    clearTimeout(idle)
    state = 'viewing'
    enter(id)
    if (id) beat()
  })

  const visibility = () => {
    if (document.visibilityState === 'visible') {
      current = conversationId.value
      beat()
    } else if (current) report(current, 'left')
  }
  const leave = () => {
    if (current) report(current, 'left')
    current = null
  }

  let channel: any = null
  let beats: ReturnType<typeof setInterval> | undefined
  let clock: ReturnType<typeof setInterval> | undefined
  onMounted(() => {
    current = conversationId.value
    beat()
    beats = setInterval(beat, PRESENCE_BEAT_MS)
    clock = setInterval(() => { now.value = Date.now() }, 2_000)
    document.addEventListener('visibilitychange', visibility)
    window.addEventListener('pagehide', leave)
    const company = organization.value?.id
    if (!company) return
    channel = supabase.channel(`wa-presence-${company}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'whatsapp_presence', filter: `company_id=eq.${company}` },
        ({ eventType, new: row }: any) => {
          if (eventType !== 'DELETE') put({ conversation_id: row.conversation_id, user_id: row.user_id, name: row.name, state: row.state, at: Date.now() })
        })
      .subscribe()
  })
  onUnmounted(() => {
    clearTimeout(idle)
    clearInterval(beats)
    clearInterval(clock)
    document.removeEventListener('visibilitychange', visibility)
    window.removeEventListener('pagehide', leave)
    leave()
    if (channel) supabase.removeChannel(channel)
  })

  return { list, now, setTyping }
}
