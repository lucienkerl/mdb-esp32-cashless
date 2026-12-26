import type { InboxTicket, TicketStatus } from '~/lib/inbox'

/**
 * What customers sent from the public machine page: fault reports and feedback
 * (`machine_feedback`) and product wishes (`product_wishes`). Shared between the
 * inbox and the sidebar counter; both tables are company-scoped by RLS.
 */
export function useInboxTickets() {
  const supabase = useSupabaseClient() as any
  const tickets = useState<InboxTicket[]>('inbox-tickets', () => [])
  const loaded = useState<boolean>('inbox-tickets-loaded', () => false)
  const openTickets = computed(() => tickets.value.filter(t => t.status === 'new').length)

  async function load() {
    const [fb, wishes] = await Promise.all([
      supabase.from('machine_feedback')
        .select('id, type, message, email, status, created_at, machine_id, vendingMachine(name)')
        .order('created_at', { ascending: false }).limit(200),
      supabase.from('product_wishes')
        .select('id, wish_text, email, status, created_at, machine_id, vendingMachine(name)')
        .order('created_at', { ascending: false }).limit(200),
    ])
    if (fb.error || wishes.error) return
    tickets.value = [
      ...(fb.data ?? []).map((r: any): InboxTicket => ({
        id: r.id, source: 'machine_feedback', type: r.type, message: r.message, email: r.email, status: r.status,
        created_at: r.created_at, machine_id: r.machine_id, machine_name: r.vendingMachine?.name ?? null,
      })),
      ...(wishes.data ?? []).map((r: any): InboxTicket => ({
        id: r.id, source: 'product_wishes', type: 'wish', message: r.wish_text, email: r.email, status: r.status,
        created_at: r.created_at, machine_id: r.machine_id, machine_name: r.vendingMachine?.name ?? null,
      })),
    ]
    loaded.value = true
  }

  const same = (a: InboxTicket, b: InboxTicket) => a.id === b.id && a.source === b.source

  /** Admins only (RLS). Shown at once, taken back if the server refuses. */
  async function setStatus(ticket: InboxTicket, status: TicketStatus) {
    const before = ticket.status
    tickets.value = tickets.value.map(t => (same(t, ticket) ? { ...t, status } : t))
    const { error } = await supabase.from(ticket.source).update({ status }).eq('id', ticket.id)
    if (error) {
      tickets.value = tickets.value.map(t => (same(t, ticket) ? { ...t, status: before } : t))
      throw error
    }
  }

  async function remove(ticket: InboxTicket) {
    const { error } = await supabase.from(ticket.source).delete().eq('id', ticket.id)
    if (error) throw error
    tickets.value = tickets.value.filter(t => !same(t, ticket))
  }

  return { tickets, loaded, openTickets, load, setStatus, remove }
}
