import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

type Row = Record<string, any>
type Handler = (payload: Row) => void

const tables: Record<string, { data: Row[] | null; error: unknown }> = {}
const queried: string[] = []
const handlers: Record<string, Handler> = {}

function query(table: string) {
  queried.push(table)
  let single = false
  const q: any = {
    then: (ok: any, fail: any) => {
      const res = tables[table] ?? { data: [], error: null }
      return Promise.resolve(single ? { data: null, error: null } : res).then(ok, fail)
    },
  }
  for (const m of ['select', 'in', 'gte', 'lt', 'gt', 'eq', 'order', 'limit']) q[m] = () => q
  q.maybeSingle = () => { single = true; return q }
  return q
}

const channel: any = {
  on: (_type: string, f: { event: string; table: string }, cb: Handler) => {
    handlers[`${f.table}:${f.event}`] = cb
    return channel
  },
  subscribe: () => channel,
}
const removeChannel = vi.fn()

vi.mock('#imports', () => {
  const { ref } = require('vue')
  return {
    ref,
    useState: <T>(_k: string, init?: () => T) => ref(init ? init() : undefined),
    useSupabaseClient: () => ({ from: query, channel: () => channel, removeChannel }),
  }
})

import { useMachines } from '../useMachines'

const tray = (stock: number) => ({
  machine_id: 'm1', item_number: 1, product_id: 'p1', capacity: 10,
  current_stock: stock, min_stock: 2, fill_when_below: 5, products: { name: 'Cola' },
})

async function setup() {
  tables.vendingMachine = { data: [{ id: 'm1', name: 'A' }], error: null }
  tables.machine_trays = { data: [tray(10)], error: null }
  const api = useMachines()
  await api.fetchMachines()
  const stop = api.subscribeToStatusUpdates()
  queried.length = 0
  return { ...api, stop }
}

describe('useMachines realtime', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    vi.setSystemTime(new Date('2026-12-15T12:00:00Z'))
    for (const k of Object.keys(tables)) delete tables[k]
    removeChannel.mockClear()
  })
  afterEach(() => { vi.useRealTimers(); vi.restoreAllMocks() })

  it('answers a burst of tray changes with one stock refresh', async () => {
    const { machines } = await setup()
    tables.machine_trays = { data: [tray(0)], error: null }
    for (let i = 0; i < 40; i++) handlers['machine_trays:*']!({})
    await vi.advanceTimersByTimeAsync(2000)
    expect(queried).toEqual(['machine_trays', 'warehouse_stock_batches'])
    expect(machines.value[0]!.stock_percent).toBe(0)
    expect(machines.value[0]!.stock_health).toBe('critical')
  })

  it('keeps refreshing under a steady stream of changes', async () => {
    await setup()
    for (let i = 0; i < 20; i++) {
      handlers['machine_trays:*']!({})
      await vi.advanceTimersByTimeAsync(100)
    }
    expect(queried.filter(t => t === 'machine_trays').length).toBeGreaterThanOrEqual(3)
  })

  it('keeps the shown stock when the refresh fails', async () => {
    const { machines } = await setup()
    vi.spyOn(console, 'error').mockImplementation(() => {})
    tables.machine_trays = { data: null, error: { message: 'down' } }
    handlers['machine_trays:*']!({})
    await vi.advanceTimersByTimeAsync(1000)
    expect(machines.value[0]!.stock_percent).toBe(100)
  })

  it('stops refreshing once unsubscribed', async () => {
    const { stop } = await setup()
    handlers['machine_trays:*']!({})
    stop()
    await vi.advanceTimersByTimeAsync(1000)
    expect(queried).toEqual([])
    expect(removeChannel).toHaveBeenCalledTimes(1)
  })

  it('books a sale into the day and month it was made', async () => {
    const { machines } = await setup()
    const sale = (created_at: string) =>
      handlers['sales:INSERT']!({ new: { machine_id: 'm1', item_price: 2, item_number: 1, created_at } })
    sale('2026-12-15T11:00:00Z')
    sale('2026-12-14T11:00:00Z') // late, from an offline device
    sale('2026-11-20T11:00:00Z')
    expect(machines.value[0]).toMatchObject({
      today_revenue: 2, yesterday_revenue: 2, this_month_revenue: 4, last_month_revenue: 2,
      last_sale_at: '2026-12-15T11:00:00Z',
    })
  })

  it('re-reads the totals when a sale is deleted', async () => {
    await setup()
    handlers['machine_trays:*']!({})
    handlers['sales:DELETE']!({ old: { id: 's1' } })
    await vi.advanceTimersByTimeAsync(1000)
    expect(queried).toContain('vendingMachine')
    expect(queried.filter(t => t === 'machine_trays')).toHaveLength(1)
  })
})
