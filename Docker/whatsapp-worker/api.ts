/** Small PostgREST/Storage client; the worker has no dependencies. */

const BUCKET = 'whatsapp-media'

export class Api {
  constructor(private url: string, private key: string) {}

  private async call(method: string, path: string, init: { json?: unknown; body?: BodyInit; headers?: HeadersInit; signal?: AbortSignal } = {}) {
    const response = await fetch(this.url + path, {
      method,
      body: init.json === undefined ? init.body : JSON.stringify(init.json),
      headers: {
        apikey: this.key, Authorization: `Bearer ${this.key}`,
        ...(init.json === undefined ? {} : { 'Content-Type': 'application/json' }),
        ...init.headers as Record<string, string>,
      },
      signal: init.signal ?? AbortSignal.timeout(30_000),
    })
    if (!response.ok) {
      const text = await response.text().catch(() => '')
      throw new Error(`${method} ${path.split('?')[0]}: ${response.status} ${text.slice(0, 200)}`)
    }
    return response
  }

  async rpc<T>(name: string, args: Record<string, unknown> = {}): Promise<T> {
    const response = await this.call('POST', `/rest/v1/rpc/${name}`, { json: args })
    const text = await response.text()
    return (text ? JSON.parse(text) : null) as T
  }

  async select<T>(query: string): Promise<T[]> {
    return await (await this.call('GET', `/rest/v1/${query}`)).json()
  }

  /** Returns how many rows were changed. */
  async update(query: string, patch: Record<string, unknown>): Promise<number> {
    const response = await this.call('PATCH', `/rest/v1/${query}${query.includes('select=') ? '' : '&select=id'}`,
      { json: patch, headers: { Prefer: 'return=representation' } })
    return (await response.json()).length
  }

  async delete(query: string): Promise<void> {
    await (await this.call('DELETE', `/rest/v1/${query}`)).body?.cancel()
  }

  async download(path: string, target: string, signal: AbortSignal): Promise<void> {
    const response = await this.call('GET', `/storage/v1/object/${BUCKET}/${encodePath(path)}`, { signal })
    await response.body!.pipeTo((await Deno.create(target)).writable)
  }

  async upload(path: string, source: string, contentType: string, signal: AbortSignal): Promise<void> {
    const file = await Deno.open(source)
    const response = await this.call('POST', `/storage/v1/object/${BUCKET}/${encodePath(path)}`, {
      body: file.readable, headers: { 'Content-Type': contentType, 'x-upsert': 'true' }, signal,
    })
    await response.body?.cancel()
  }

  async removeFiles(paths: string[]): Promise<void> {
    await (await this.call('DELETE', `/storage/v1/object/${BUCKET}`, { json: { prefixes: paths } })).body?.cancel()
  }
}

/** `fetch` resolves ".." itself, which would leave the company's folder. */
export function encodePath(path: string): string {
  const parts = path.split('/')
  if (parts.some((part) => part === '' || part === '.' || part === '..')) throw new Error('invalid file path')
  return parts.map(encodeURIComponent).join('/')
}
