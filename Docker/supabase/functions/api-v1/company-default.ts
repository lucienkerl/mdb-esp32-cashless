/** Company column of the tables the API can insert into. */
const COMPANY_COLUMN: Record<string, string> = {
  vendingMachine: 'company',
  products: 'company',
  product_category: 'company',
  warehouses: 'company_id',
  warehouse_stock_batches: 'company_id',
}

/**
 * Fill in the API key's company on inserted rows that do not name one.
 *
 * Row-level security only accepts rows of the key's own company, but an API
 * client has no way to look that ID up. A row that names a company is left
 * alone, so naming another company is still rejected by the database.
 */
export function withCompany(table: string, body: string, companyId: string): string {
  const column = COMPANY_COLUMN[table]
  if (!column) return body

  let parsed: unknown
  try {
    parsed = JSON.parse(body)
  } catch {
    return body // let PostgREST report the malformed body
  }

  const fill = (row: unknown) =>
    row !== null && typeof row === 'object' && !Array.isArray(row)
      ? { ...row, [column]: (row as Record<string, unknown>)[column] ?? companyId }
      : row

  return JSON.stringify(Array.isArray(parsed) ? parsed.map(fill) : fill(parsed))
}
