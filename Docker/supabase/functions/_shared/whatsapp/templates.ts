/**
 * Message templates: the only way to write to a customer whose last message is
 * older than 24 hours. Meta approves them beforehand and charges per delivered
 * message (category marketing / utility / authentication, price per country).
 *
 * We support what a member can fill in by hand: a text header, a body with
 * `{{1}}` or `{{name}}` placeholders, a footer and buttons without variables.
 * Templates with a media header or a variable button are listed as
 * unsupported, so nobody sends half a template.
 */
import { graphRequest, type GraphResult, type Recipient } from './client.ts'

export interface Template {
  name: string
  language: string
  category: string
  /** Placeholders in order of appearance: '1', '2' … or the names. */
  params: string[]
  named: boolean
  header: string | null
  body: string
  footer: string | null
  buttons: string[]
  supported: boolean
}

export const MAX_PARAM = 1024
const PLACEHOLDER = /\{\{\s*([A-Za-z0-9_]+)\s*\}\}/g
const HAS_PLACEHOLDER = /\{\{\s*[A-Za-z0-9_]+\s*\}\}/

interface RawComponent {
  type?: string
  format?: string
  text?: string
  buttons?: { type?: string; text?: string; url?: string; example?: unknown }[]
}

function placeholders(text: string): string[] {
  const out: string[] = []
  for (const m of text.matchAll(PLACEHOLDER)) if (!out.includes(m[1])) out.push(m[1])
  return out
}

/** Meta's `message_templates` answer → approved templates, sorted by name. */
export function parseTemplates(data: Record<string, unknown>): Template[] {
  const rows = Array.isArray(data.data) ? data.data as Record<string, unknown>[] : []
  const out: Template[] = []
  for (const row of rows) {
    if (row.status !== 'APPROVED' || typeof row.name !== 'string' || typeof row.language !== 'string') continue
    const components = Array.isArray(row.components) ? row.components as RawComponent[] : []
    const of = (type: string) => components.find(c => c.type?.toUpperCase() === type)
    const header = of('HEADER')
    const body = of('BODY')?.text ?? ''
    const buttons = of('BUTTONS')?.buttons ?? []
    const textHeader = header && (header.format ?? 'TEXT').toUpperCase() === 'TEXT' ? header.text ?? '' : null
    const supported = Boolean(body) && (!header || textHeader !== null) &&
      (textHeader === null || !HAS_PLACEHOLDER.test(textHeader)) &&
      buttons.every(b => !HAS_PLACEHOLDER.test(b.url ?? ''))
    const params = placeholders(body)
    out.push({
      name: row.name,
      language: row.language,
      category: typeof row.category === 'string' ? row.category.toLowerCase() : 'utility',
      params,
      named: row.parameter_format === 'NAMED' || params.some(p => !/^\d+$/.test(p)),
      header: textHeader || null,
      body,
      footer: of('FOOTER')?.text ?? null,
      buttons: buttons.map(b => b.text ?? '').filter(Boolean),
      supported,
    })
  }
  return out.sort((a, b) => a.name.localeCompare(b.name) || a.language.localeCompare(b.language))
}

/** Values for every placeholder, trimmed; null when one is missing or too long. */
export function templateValues(t: Template, raw: unknown): string[] | null {
  if (!Array.isArray(raw) || raw.length !== t.params.length) return null
  const values = raw.map(v => (typeof v === 'string' ? v.replaceAll('\u0000', '').replace(/\s+/g, ' ').trim() : ''))
  return values.every(v => v && v.length <= MAX_PARAM) ? values : null
}

/** The text the customer sees, for the chat history and the notification. */
export function renderTemplate(t: Template, values: string[]): string {
  const fill = (text: string) => text.replace(PLACEHOLDER, (all, key) => {
    const i = t.params.indexOf(key)
    return i >= 0 ? values[i] : all
  })
  return [t.header, fill(t.body), t.footer].filter(Boolean).join('\n\n')
}

export function templateMessage(to: Recipient, t: Template, values: string[]): Record<string, unknown> {
  return {
    messaging_product: 'whatsapp',
    recipient_type: 'individual',
    ...(to.waId ? { to: to.waId } : { recipient: to.userId }),
    type: 'template',
    template: {
      name: t.name,
      language: { code: t.language },
      ...(values.length
        ? {
          components: [{
            type: 'body',
            parameters: values.map((text, i) => ({
              type: 'text', text, ...(t.named ? { parameter_name: t.params[i] } : {}),
            })),
          }],
        }
        : {}),
    },
  }
}

/** Approved templates of a messaging account (WABA). */
export async function fetchTemplates(accessToken: string, wabaId: string): Promise<GraphResult & { templates?: Template[] }> {
  const result = await graphRequest(accessToken, 'GET',
    `${wabaId}/message_templates?fields=name,language,status,category,components,parameter_format&limit=200`)
  return result.outcome === 'ok' ? { ...result, templates: parseTemplates(result.data) } : result
}
