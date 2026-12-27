import type { Ref } from 'vue'
import {
  lastArrivedId, lastInboundId, mediaKind, mergeMessages, uploadPath, type MediaKind, type MessageInfo, type MessageType, type WhatsAppMessage,
  type WhatsAppTemplate,
} from '~/lib/whatsapp'
import { callWhatsApp, WhatsAppError } from './useWhatsAppInbox'

/** `local`: not confirmed by the server yet; 'stuck' = gave up for now, the user can try again. */
export type ChatMessage = WhatsAppMessage & { local?: 'sending' | 'stuck', local_url?: string | null }

interface OutboxEntry {
  message: ChatMessage
  companyId: string
  file: Blob | null
  replyToId: string | null
  /** Newest message when this one was begun; see newer_reply. */
  seenId: string | null
  attempts: number
  running: boolean
}

const PAGE = 50
const COLUMNS = 'id, conversation_id, wamid, client_id, direction, type, body, reply_to_wamid, reaction_in, reaction_out, '
  + 'media_path, playback_path, thumb_path, mime_type, file_name, file_size, duration_ms, media_status, payload, '
  + 'status, error_code, error_text, sent_by, wa_timestamp, created_at'
const RETRY_MS = [2_000, 6_000, 15_000]

/**
 * Messages on their way, by client_id. Outside the composable, so switching
 * chats or pages does not lose them; repeating a send with the same client_id
 * never delivers twice.
 */
const outbox = reactive(new Map<string, OutboxEntry>())
const urls = new Map<string, { url: string, until: number }>()
const names = reactive(new Map<string, string>())

export function clearWhatsAppMemory() {
  for (const { message } of outbox.values()) if (message.local_url) URL.revokeObjectURL(message.local_url)
  outbox.clear()
  urls.clear()
  names.clear()
}

export function useWhatsAppChat(conversationId: Ref<string>) {
  const supabase = useSupabaseClient() as any
  const user = useSupabaseUser()
  const { organization } = useOrganization()

  const stored = ref<WhatsAppMessage[]>([])
  const loading = ref(true)
  const loadingOlder = ref(false)
  const hasOlder = ref(false)
  const failed = ref(false)

  const messages = computed<ChatMessage[]>(() => {
    const local = [...outbox.values()].map(e => e.message).filter(m => m.conversation_id === conversationId.value)
    return mergeMessages<ChatMessage>(local, stored.value)
  })

  // ── Loading ───────────────────────────────────────────────────────────────

  const query = (id: string) => supabase.from('whatsapp_messages').select(COLUMNS)
    .eq('conversation_id', id).order('wa_timestamp', { ascending: false }).order('id').limit(PAGE)

  async function loadNames(rows: WhatsAppMessage[]) {
    const ids = [...new Set(rows.map(m => m.sent_by).filter((id): id is string => !!id && !names.has(id)))]
    if (!ids.length) return
    const { data } = await supabase.from('users').select('id, first_name, last_name, email').in('id', ids)
    for (const u of data ?? []) {
      names.set(u.id, [u.first_name, u.last_name].filter(Boolean).join(' ').trim() || u.email || '')
    }
  }

  function take(rows: WhatsAppMessage[]) {
    stored.value = mergeMessages(stored.value, rows)
    for (const m of rows) {
      const entry = m.client_id ? outbox.get(m.client_id) : undefined
      if (!entry) continue
      if (entry.message.local_url) URL.revokeObjectURL(entry.message.local_url)
      outbox.delete(m.client_id!)
    }
    loadNames(rows)
  }

  async function load() {
    const id = conversationId.value
    const { data, error } = await query(id)
    if (id !== conversationId.value) return
    failed.value = !!error && stored.value.length === 0
    if (!error) {
      if (stored.value.length === 0) hasOlder.value = data.length === PAGE
      // After a long absence more than a page may be missing: start over rather
      // than show a gap.
      const known = new Set(stored.value.map(m => m.id))
      if (stored.value.length && data.length === PAGE && !data.some((m: WhatsAppMessage) => known.has(m.id))) {
        stored.value = []
        hasOlder.value = true
      }
      take(data)
    }
    loading.value = false
  }

  async function loadOlder() {
    const oldest = stored.value[0]
    if (!oldest || !hasOlder.value || loadingOlder.value) return
    loadingOlder.value = true
    const id = conversationId.value
    // `lte`: several messages can share a second. Known ones are merged away.
    const { data, error } = await query(id).lte('wa_timestamp', oldest.wa_timestamp)
    if (id === conversationId.value && !error) {
      const before = stored.value.length
      take(data)
      hasOlder.value = data.length === PAGE && stored.value.length > before
    }
    loadingOlder.value = false
  }

  let readUpTo: string | null = null
  let seenUpTo: string | null = null
  let channel: any = null
  function unsubscribe() {
    if (channel) supabase.removeChannel(channel)
    channel = null
  }
  watch(conversationId, (id) => {
    unsubscribe()
    stored.value = []
    loading.value = true
    failed.value = false
    hasOlder.value = false
    readUpTo = null
    seenUpTo = null
    if (!id) return
    load()
    channel = supabase
      .channel(`wa-chat-${id}`)
      .on('postgres_changes',
        { event: '*', schema: 'public', table: 'whatsapp_messages', filter: `conversation_id=eq.${id}` },
        ({ eventType, new: row }: any) => { if (eventType !== 'DELETE') take([row]) })
      .subscribe((status: string) => { if (status === 'SUBSCRIBED') load() })
  }, { immediate: true })

  // ── Read receipts ─────────────────────────────────────────────────────────

  /** Only while somebody is actually looking at the chat. */
  async function markRead() {
    const last = lastInboundId(stored.value)
    if (!last || last === readUpTo || document.visibilityState !== 'visible' || !document.hasFocus()) return
    readUpTo = last
    try {
      await callWhatsApp(supabase, 'whatsapp-send', {
        action: 'read', conversation_id: conversationId.value, up_to_message_id: last,
      })
    } catch {
      if (readUpTo === last) readUpTo = null // the next message or focus tries again
    }
  }
  watch(() => lastInboundId(stored.value), () => { markRead() })

  /** How far this member has read, for the message info of the others. */
  async function markSeen() {
    const last = lastArrivedId(stored.value)
    if (!last || last === seenUpTo || document.visibilityState !== 'visible' || !document.hasFocus()) return
    seenUpTo = last
    let ok = false
    try {
      const { error } = await supabase.rpc('whatsapp_member_seen', { p_conversation_id: conversationId.value, p_up_to_message_id: last })
      ok = !error
    } catch { /* offline */ }
    if (!ok && seenUpTo === last) seenUpTo = null // the next message or focus tries again
  }
  watch(() => lastArrivedId(stored.value), () => { markSeen() })
  const attention = () => { markRead(); markSeen() }

  /** Exact times, statuses and who in the team read it (`whatsapp_message_info`). */
  async function messageInfo(messageId: string): Promise<MessageInfo> {
    const { data, error } = await supabase.rpc('whatsapp_message_info', { p_message_id: messageId })
    if (error) throw error
    return data as MessageInfo
  }

  // ── Sending ───────────────────────────────────────────────────────────────

  async function deliver(clientId: string) {
    const entry = outbox.get(clientId)
    if (!entry || entry.running) return
    entry.running = true
    entry.message.local = 'sending'
    const m = entry.message
    const target = { conversation_id: m.conversation_id, client_id: clientId, reply_to_message_id: entry.replyToId, seen_message_id: entry.seenId }
    try {
      let body: Record<string, unknown> = { action: 'text', ...target, text: m.body }
      if (entry.file) {
        const path = uploadPath(entry.companyId, clientId, m.file_name ?? '')
        const { error } = await supabase.storage.from('whatsapp-media')
          .upload(path, entry.file, { contentType: m.mime_type ?? 'application/octet-stream', upsert: false })
        // Already there: an earlier attempt got this far.
        if (error && !/exists|duplicate/i.test(`${error.message} ${error.error ?? ''}`)) {
          const status = Number(error.statusCode ?? error.status) || 0
          throw new WhatsAppError(status === 413 ? 'file_too_large' : status >= 400 && status < 500 ? 'upload_failed' : 'network', status)
        }
        body = {
          action: 'media', ...target, type: m.type, path, mime_type: m.mime_type, file_name: m.file_name, text: m.body ?? '',
        }
      }
      const { message } = await callWhatsApp<{ message: WhatsAppMessage }>(supabase, 'whatsapp-send', body)
      if (message.conversation_id === conversationId.value) {
        take([message])
      } else {
        if (m.local_url) URL.revokeObjectURL(m.local_url)
        outbox.delete(clientId)
      }
    } catch (err) {
      entry.running = false
      const e = err instanceof WhatsAppError ? err : new WhatsAppError('network', 0)
      if (e.code === 'newer_reply' && e.answer?.message) {
        // A colleague was faster. Repeating it now is the person's decision.
        entry.seenId = e.answer.message.id
        if (m.conversation_id === conversationId.value) take([e.answer.message])
      }
      const again = e.status === 0 || e.status >= 500
      if (again && entry.attempts < RETRY_MS.length) {
        setTimeout(() => deliver(clientId), RETRY_MS[entry.attempts++])
        return
      }
      entry.message.local = 'stuck'
      entry.message.error_text = e.code
    }
  }

  function enqueue(type: MessageType, text: string | null, file: File | null, replyTo: ChatMessage | null, seenId: string | null, durationMs: number | null = null) {
    const clientId = randomUuid()
    const now = new Date().toISOString()
    outbox.set(clientId, {
      companyId: organization.value!.id,
      file, replyToId: replyTo?.id ?? null, seenId, attempts: 0, running: false,
      message: {
        id: `local-${clientId}`, conversation_id: conversationId.value, wamid: null, client_id: clientId, direction: 'out',
        type, body: text, reply_to_wamid: replyTo?.wamid ?? null, reaction_in: null, reaction_out: null,
        media_path: null, playback_path: null, thumb_path: null, mime_type: file?.type || null, file_name: file?.name ?? null,
        file_size: file?.size ?? null, duration_ms: durationMs, media_status: file ? 'ready' : null, status: 'sending',
        error_code: null, error_text: null, sent_by: (user.value as any)?.id ?? (user.value as any)?.sub ?? null,
        wa_timestamp: now, created_at: now, payload: null,
        local: 'sending', local_url: file ? URL.createObjectURL(file) : null,
      },
    })
    deliver(clientId)
  }

  const sendText = (text: string, replyTo: ChatMessage | null, seenId: string | null) => enqueue('text', text, null, replyTo, seenId)
  const sendFile = (file: File, caption: string, replyTo: ChatMessage | null, seenId: string | null, kind: MediaKind = mediaKind(file.type)) =>
    enqueue(kind, caption || null, file, replyTo, seenId)
  const sendVoice = (file: File, durationMs: number, replyTo: ChatMessage | null, seenId: string | null) =>
    enqueue('voice', null, file, replyTo, seenId, durationMs)

  /**
   * Same client_id for what never got through, `retry` for what Meta refused.
   * Throws `newer_reply` with the reply when a colleague answered since; `seenId`
   * = that reply once the person wants both.
   */
  async function retry(m: ChatMessage, seenId = m.id) {
    if (m.local) {
      const entry = outbox.get(m.client_id!)
      if (entry) entry.attempts = 0
      return await deliver(m.client_id!)
    }
    const { message } = await callWhatsApp<{ message: WhatsAppMessage }>(supabase, 'whatsapp-send', { action: 'retry', message_id: m.id, seen_message_id: seenId })
    if (message.conversation_id === conversationId.value) take([message])
  }

  /** Approved templates of this chat's number (Meta's list, fetched on demand). */
  async function templates(): Promise<WhatsAppTemplate[]> {
    const id = conversationId.value
    if (!id) return []
    const { templates } = await callWhatsApp<{ templates: WhatsAppTemplate[] }>(supabase, 'whatsapp-send', { action: 'templates', conversation_id: id })
    return templates
  }

  /**
   * Sends a template: the only way to write after the 24 h window, and charged
   * by Meta. Throws `newer_reply` like a text when a colleague answered since.
   */
  async function sendTemplate(t: Pick<WhatsAppTemplate, 'name' | 'language'>, params: string[], seenId: string | null) {
    const id = conversationId.value
    if (!id) return
    const { message } = await callWhatsApp<{ message: WhatsAppMessage }>(supabase, 'whatsapp-send', {
      action: 'template', conversation_id: id, client_id: randomUuid(), name: t.name, language: t.language, params,
      seen_message_id: seenId,
    })
    if (message.conversation_id === conversationId.value) take([message])
  }

  /** Own messages held back because a colleague replied first. */
  const held = computed(() => messages.value.filter(m => m.local === 'stuck' && m.error_text === 'newer_reply'))
  /** Newest message of the server: what somebody who starts to write has seen. */
  const newestId = computed(() => stored.value.at(-1)?.id ?? null)

  /** "Do not send": text is returned for the composer, files stay as unsent. */
  function takeBack(): string {
    const texts: string[] = []
    for (const m of held.value) {
      if (m.type === 'text') {
        texts.push(m.body ?? '')
        discard(m)
      } else {
        outbox.get(m.client_id!)!.message.error_text = 'held'
      }
    }
    return texts.join('\n')
  }

  function discard(m: ChatMessage) {
    if (m.local_url) URL.revokeObjectURL(m.local_url)
    if (m.client_id) outbox.delete(m.client_id)
  }

  async function react(m: ChatMessage, emoji: string) {
    const before = m.reaction_out
    const set = (reaction_out: string | null) => {
      stored.value = stored.value.map(x => (x.id === m.id ? { ...x, reaction_out } : x))
    }
    set(emoji || null)
    try {
      await callWhatsApp(supabase, 'whatsapp-send', { action: 'reaction', message_id: m.id, emoji })
    } catch (err) {
      set(before)
      throw err
    }
  }

  async function retryMedia(m: ChatMessage) {
    const { error } = await supabase.rpc('whatsapp_retry_media', { p_message_id: m.id })
    if (error) throw error
  }

  /** Signed URLs last an hour; hand out none that is about to expire. */
  async function fileUrl(path: string, downloadAs?: string): Promise<string | null> {
    const key = `${path}|${downloadAs ?? ''}`
    const known = urls.get(key)
    if (known && known.until > Date.now()) return known.url
    const { data, error } = await supabase.storage.from('whatsapp-media')
      .createSignedUrl(path, 3600, downloadAs ? { download: downloadAs } : undefined)
    if (error || !data?.signedUrl) return null
    urls.set(key, { url: data.signedUrl, until: Date.now() + 50 * 60_000 })
    return data.signedUrl
  }

  // ── Page events ───────────────────────────────────────────────────────────

  const online = () => {
    for (const [id, entry] of outbox) {
      if (entry.message.local === 'stuck' && entry.message.error_text === 'network') deliver(id)
    }
  }
  const leaving = (e: BeforeUnloadEvent) => { if (outbox.size) e.preventDefault() }
  onMounted(() => {
    window.addEventListener('focus', attention)
    document.addEventListener('visibilitychange', attention)
    window.addEventListener('online', online)
    window.addEventListener('beforeunload', leaving)
  })
  onUnmounted(() => {
    unsubscribe()
    window.removeEventListener('focus', attention)
    document.removeEventListener('visibilitychange', attention)
    window.removeEventListener('online', online)
    window.removeEventListener('beforeunload', leaving)
  })
  useAppResume().onResume(load)

  return {
    messages, names, held, newestId, takeBack, loading, loadingOlder, hasOlder, failed, load, loadOlder,
    sendText, sendFile, sendVoice, retry, discard, react, retryMedia, fileUrl, messageInfo, templates, sendTemplate,
  }
}

/** crypto.randomUUID needs HTTPS; the app is also used over plain HTTP in the LAN. */
export function randomUuid(): string {
  const b = crypto.getRandomValues(new Uint8Array(16))
  b[6] = (b[6]! & 0x0F) | 0x40
  b[8] = (b[8]! & 0x3F) | 0x80
  const hex = [...b].map(x => x.toString(16).padStart(2, '0')).join('')
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}
