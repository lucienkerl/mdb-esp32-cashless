import type { Ref } from 'vue'
import { unreadChats, type WhatsAppConversation } from '~/lib/whatsapp'
import { clearWhatsAppMemory } from './useWhatsAppChat'

/** Everything the client may ask of the WhatsApp edge functions. Throws `WhatsAppError`. */
export class WhatsAppError extends Error {
  /** 0 = the server was not reached, so nothing is known about the outcome. */
  constructor(readonly code: string, readonly status: number, readonly detail: string | null = null, readonly answer: any = null) {
    super(code)
  }
}

export async function callWhatsApp<T>(
  supabase: any, name: 'whatsapp-send' | 'whatsapp-channel', body?: Record<string, unknown>,
): Promise<T> {
  const { data, error } = await supabase.functions.invoke(name, body ? { body } : { method: 'GET' })
  if (!error) return data as T
  const response: Response | undefined = error.name === 'FunctionsHttpError' ? error.context : undefined
  if (!response) throw new WhatsAppError('network', 0)
  const answer = await response.json().catch(() => null)
  throw new WhatsAppError(answer?.error ?? 'internal_error', response.status,
    typeof answer?.message === 'string' ? answer.message : null, answer)
}

const COLUMNS = 'id, channel_id, wa_user_id, wa_id, username, profile_name, custom_name, machine_id, status, unread_count, marked_unread, '
  + 'last_message_at, last_message_preview, last_message_type, last_message_direction, last_inbound_at'
const PAGE = 1000

/**
 * The company's chat list, shared between the sidebar counter and the inbox.
 * `start()` once in the layout; it follows the signed-in company by itself.
 */
export function useWhatsAppInbox() {
  const supabase = useSupabaseClient() as any
  const user = useSupabaseUser() as Ref<any>
  const { organization } = useOrganization()
  const owner = computed(() => {
    const id = user.value?.id ?? user.value?.sub
    return id && organization.value?.id ? `${id} ${organization.value.id}` : null
  })

  const conversations = useState<WhatsAppConversation[]>('wa-conversations', () => [])
  const channelEnabled = useState<boolean>('wa-channel-enabled', () => false)
  const loaded = useState<boolean>('wa-loaded', () => false)
  const failed = useState<boolean>('wa-failed', () => false)
  const loadedFor = useState<string | null>('wa-company', () => null)

  /** Without a number and without chats the app looks as if WhatsApp did not exist. */
  const visible = computed(() => channelEnabled.value || conversations.value.length > 0)
  const unread = computed(() => unreadChats(conversations.value))

  async function refresh() {
    const me = owner.value
    if (!me) return
    const [channels, chats] = await Promise.all([
      supabase.from('whatsapp_channels').select('id').eq('enabled', true).limit(1),
      supabase.from('whatsapp_conversations').select(COLUMNS)
        .order('last_message_at', { ascending: false, nullsFirst: false }).limit(PAGE),
    ])
    // Company switched or signed out while loading.
    if (owner.value !== me) return
    failed.value = !!(channels.error || chats.error)
    if (failed.value) return
    channelEnabled.value = channels.data.length > 0
    conversations.value = chats.data
    loaded.value = true
    loadedFor.value = me
  }

  function upsert(row: WhatsAppConversation) {
    const at = conversations.value.findIndex(c => c.id === row.id)
    if (at < 0) conversations.value = [row, ...conversations.value]
    else conversations.value = conversations.value.map((c, i) => (i === at ? { ...c, ...row } : c))
  }

  /** Changes shown at once, taken back if the server refuses. */
  async function update(id: string, patch: Partial<Pick<WhatsAppConversation, 'status' | 'machine_id' | 'custom_name' | 'marked_unread'>>) {
    const before = conversations.value.find(c => c.id === id)
    if (!before) return
    upsert({ ...before, ...patch })
    const { error } = await supabase.rpc('whatsapp_update_conversation', { p_conversation_id: id, p_patch: patch })
    if (error) {
      const now = conversations.value.find(c => c.id === id) ?? before
      upsert({ ...now, ...Object.fromEntries(Object.keys(patch).map(k => [k, (before as any)[k]])) })
      throw error
    }
  }

  function start() {
    let channel: any = null
    const stop = () => {
      if (channel) supabase.removeChannel(channel)
      channel = null
    }
    watch(owner, (me) => {
      stop()
      if (loadedFor.value !== me) {
        // Never show one company's chats to another user on a shared browser.
        conversations.value = []
        channelEnabled.value = false
        loaded.value = false
        loadedFor.value = null
        clearWhatsAppMemory()
      }
      if (!me) return
      const company = organization.value!.id
      refresh()
      channel = supabase
        .channel(`wa-conversations-${company}`)
        .on('postgres_changes',
          { event: '*', schema: 'public', table: 'whatsapp_conversations', filter: `company_id=eq.${company}` },
          ({ eventType, new: row }: any) => { if (eventType !== 'DELETE') upsert(row) })
        // Also after every reconnect: what happened meanwhile was not delivered.
        .subscribe((status: string) => { if (status === 'SUBSCRIBED') refresh() })
    }, { immediate: true })
    onUnmounted(stop)
    useAppResume().onResume(refresh)
  }

  return { conversations, channelEnabled, visible, unread, loaded, failed, refresh, update, start }
}
