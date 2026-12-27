import { assertEquals } from 'jsr:@std/assert'
import { withCompany } from './company-default.ts'

const fill = (table: string, body: unknown) => JSON.parse(withCompany(table, JSON.stringify(body), 'c1'))

Deno.test('fills the company column of the target table', () => {
  assertEquals(fill('products', { name: 'Cola' }), { name: 'Cola', company: 'c1' })
  assertEquals(fill('warehouses', { name: 'Main' }), { name: 'Main', company_id: 'c1' })
})

Deno.test('fills every row of a bulk insert', () => {
  assertEquals(fill('products', [{ name: 'a' }, { name: 'b', company: null }]), [
    { name: 'a', company: 'c1' },
    { name: 'b', company: 'c1' },
  ])
})

Deno.test('keeps a company named by the client, so RLS can reject it', () => {
  assertEquals(fill('products', { name: 'Cola', company: 'other' }), { name: 'Cola', company: 'other' })
})

Deno.test('leaves tables without a company column and invalid JSON untouched', () => {
  assertEquals(fill('machine_trays', { item_number: 1 }), { item_number: 1 })
  assertEquals(withCompany('products', '{oops', 'c1'), '{oops')
})
