import { describe, it, expect, vi, beforeEach } from 'vitest'
import { config, DOMWrapper, flushPromises, mount } from '@vue/test-utils'
import { computed, defineComponent, h, nextTick, onMounted, onUnmounted, reactive, ref, watch } from 'vue'
import de from '@/../i18n/locales/de.json'
import type { WhatsAppMessage } from '@/lib/whatsapp'

function lookup(key: string): unknown {
  let node: any = de
  for (const part of key.split('.')) node = node?.[part]
  return node
}
const t = (key: string, p?: Record<string, unknown>) => {
  const s = lookup(key)
  return typeof s === 'string' ? s.replace(/\{(\w+)\}/g, (_, k) => String(p?.[k] ?? `{${k}}`)) : key
}
Object.entries({ ref, computed, watch, reactive, onMounted, onUnmounted, nextTick }).forEach(([k, v]) => vi.stubGlobal(k, v))
vi.stubGlobal('useI18n', () => ({ t, te: (k: string) => typeof lookup(k) === 'string', locale: ref('de') }))
vi.stubGlobal('useSupabaseUser', () => ref({ sub: 'me' }))
vi.stubGlobal('useOrganization', () => ({ organization: ref({ id: 'co' }) }))
vi.stubGlobal('useAppResume', () => ({ onResume: () => {} }))

let rows: Partial<WhatsAppMessage>[] = []
let sends: any[] = []
let answer: (body: any) => any = () => ({ data: { ok: true }, error: null })
let uploads: string[] = []
let uploadError: any = null
let presence: any[] = []
let rpcs: { fn: string, args: any }[] = []
const info = {
  id: 'hallo', direction: 'in', type: 'text', wa_timestamp: '2026-12-26T10:00:00Z', created_at: '2026-12-26T10:00:02Z',
  status: null, status_times: {}, error_text: null, sent_by: null, team_read_at: '2026-12-26T10:01:00Z',
  members: [{ user_id: 'ben', name: 'Ben', read_at: '2026-12-26T10:01:00Z' }, { user_id: 'me', name: 'Ich', read_at: null }],
}
config.global.stubs = {
  AppModal: defineComponent({ props: { open: Boolean, title: String }, setup: (p, { slots }) => () => (p.open ? h('div', { role: 'dialog' }, [p.title, slots.default?.()]) : null) }),
}
const query = () => {
  const q: any = { then: (r: any) => Promise.resolve({ data: rows, error: null }).then(r) }
  for (const k of ['select', 'eq', 'order', 'limit', 'lte', 'in']) q[k] = () => q
  return q
}
const channel: any = { on: () => channel, subscribe: () => channel }
vi.stubGlobal('useSupabaseClient', () => ({
  from: query,
  channel: () => channel,
  removeChannel: () => {},
  rpc: (fn: string, args: any) => {
    rpcs.push({ fn, args })
    return Promise.resolve({ data: fn === 'whatsapp_message_info' ? info : null, error: null })
  },
  functions: { invoke: (_: string, o: any) => { sends.push(o.body); return Promise.resolve(answer(o.body)) } },
  storage: { from: () => ({
    upload: (p: string) => { uploads.push(p); return Promise.resolve({ error: uploadError }) },
    createSignedUrl: () => Promise.resolve({ data: { signedUrl: 'https://files/x' }, error: null }),
  }) },
}))
URL.createObjectURL = () => 'blob:x'
URL.revokeObjectURL = () => {}

const { useWhatsAppChat, clearWhatsAppMemory, randomUuid } = await import('@/composables/useWhatsAppChat')
vi.stubGlobal('useWhatsAppChat', useWhatsAppChat)
const ChatView = (await import('../inbox/ChatView.vue')).default

const iso = (minutesAgo: number) => new Date(Date.now() - minutesAgo * 60_000).toISOString()
const message = (id: string, o: Partial<WhatsAppMessage> = {}): WhatsAppMessage => ({
  id, conversation_id: 'c', wamid: `w-${id}`, client_id: null, direction: 'in', type: 'text', body: id, reply_to_wamid: null,
  reaction_in: null, reaction_out: null, media_path: null, playback_path: null, thumb_path: null, mime_type: null, file_name: null,
  file_size: null, duration_ms: null, media_status: null, status: null, error_code: null, error_text: null, sent_by: null,
  wa_timestamp: iso(5), created_at: iso(5), payload: null, ...o,
})
function open(lastInbound = iso(5), channelEnabled = true) {
  return mount(ChatView, {
    attachTo: document.body,
    props: {
      machines: [], channelEnabled, presence, presenceNow: 1000,
      conversation: {
        id: 'c', channel_id: 'ch', wa_user_id: null, wa_id: '49170', username: null, profile_name: 'Maria', custom_name: null, machine_id: null,
        status: 'open', unread_count: 0, last_message_at: lastInbound, last_message_preview: null, last_message_type: 'text', last_message_direction: 'in', last_inbound_at: lastInbound,
      },
    },
  })
}
const saved = (body: any, o: Partial<WhatsAppMessage> = {}) =>
  ({ data: { message: message('srv', { direction: 'out', status: 'sent', client_id: body.client_id, body: body.text, wa_timestamp: iso(0), ...o }) }, error: null })
const offline = { data: null, error: { name: 'FunctionsFetchError' } }
async function type(w: ReturnType<typeof open>, text: string) {
  await w.find('textarea').setValue(text)
  await w.find('[aria-label="Senden"]').trigger('click')
}

beforeEach(() => {
  document.body.innerHTML = ''
  sessionStorage.clear()
  clearWhatsAppMemory()
  rows = [message('hallo')]
  sends = []
  uploads = []
  presence = []
  rpcs = []
  uploadError = null
  answer = () => ({ data: { ok: true }, error: null })
  document.hasFocus = () => true
})

describe('WhatsApp chat', () => {
  it('shows customer text as text, never as HTML', async () => {
    rows = [message('x', { body: '<img src=x onerror=alert(1)> https://a.de' })]
    const w = open()
    await flushPromises()
    expect(w.text()).toContain('<img src=x onerror=alert(1)>')
    expect(w.find('img').exists()).toBe(false)
    expect(w.find('a[target=_blank]').attributes('href')).toBe('https://a.de')
  })

  it('marks as read only while someone is looking', async () => {
    document.hasFocus = () => false
    const w = open()
    await flushPromises()
    expect(sends).toEqual([])
    document.hasFocus = () => true
    window.dispatchEvent(new Event('focus'))
    await flushPromises()
    expect(sends).toEqual([{ action: 'read', conversation_id: 'c', up_to_message_id: 'hallo' }])
    w.unmount()
  })

  it('reports how far I have read, in either direction, only while I am looking', async () => {
    rows = [message('hallo'), message('antwort', { direction: 'out', status: 'sent', created_at: iso(1), wa_timestamp: iso(1) })]
    document.hasFocus = () => false
    const w = open()
    await flushPromises()
    expect(rpcs.filter(r => r.fn === 'whatsapp_member_seen')).toEqual([])
    document.hasFocus = () => true
    window.dispatchEvent(new Event('focus'))
    await flushPromises()
    expect(rpcs.filter(r => r.fn === 'whatsapp_member_seen'))
      .toEqual([{ fn: 'whatsapp_member_seen', args: { p_conversation_id: 'c', p_up_to_message_id: 'antwort' } }])
    w.unmount()
  })

  it('shows the message info: times and who in the team read it', async () => {
    const w = open()
    await flushPromises()
    await w.find('#wa-hallo [data-testid=bubble]').trigger('click')
    await w.find('[aria-label="Info"]').trigger('click')
    await flushPromises()
    expect(rpcs).toContainEqual({ fn: 'whatsapp_message_info', args: { p_message_id: 'hallo' } })
    const dialog = w.find('[role=dialog]')
    expect(dialog.text()).toContain('Vom Kunden gesendet')
    expect(dialog.text()).toContain('Ben')
    expect(dialog.text()).toContain('Noch nicht gelesen')
    expect(dialog.text()).toContain('Du')
  })

  it('reacts from the bar, from more emojis and with a double tap, and takes it back from the chip', async () => {
    const w = open()
    await flushPromises()
    const bubble = () => w.find('#wa-hallo [data-testid=bubble]')
    await bubble().trigger('click')
    await w.find('[aria-label="Mit 😂 reagieren"]').trigger('click')
    expect(sends.at(-1)).toMatchObject({ action: 'reaction', emoji: '😂' })
    await bubble().trigger('click')
    await w.find('[aria-label="Weitere Emojis"]').trigger('click')
    await w.find('[data-testid=more-reactions] [aria-label="Mit 🎉 reagieren"]').trigger('click')
    expect(sends.at(-1)).toMatchObject({ action: 'reaction', emoji: '🎉' })
    // Double tap on a phone: thumbs up, and the bar does not stay open.
    await bubble().trigger('pointerdown', { pointerType: 'touch' })
    await bubble().trigger('click')
    await bubble().trigger('click')
    expect(sends.at(-1)).toMatchObject({ action: 'reaction', emoji: '👍' })
    expect(w.find('[data-testid=reaction-bar]').exists()).toBe(false)
    await flushPromises()
    await w.find('[data-testid=reaction-chip]').trigger('click')
    const list = w.find('[data-testid=reaction-list]')
    expect(list.text()).toContain('Ihr (Team)')
    await list.findAll('button').find(b => b.text().includes('Tippen zum Entfernen'))!.trigger('click')
    expect(sends.at(-1)).toMatchObject({ action: 'reaction', emoji: '' })
  })

  it('replies when a message is swiped to the right on a phone', async () => {
    const w = open()
    await flushPromises()
    const bubble = w.find('#wa-hallo [data-testid=bubble]')
    const at = (x: number, y = 100) => ({ pointerType: 'touch', pointerId: 1, clientX: x, clientY: y })
    // Mostly downwards: that is scrolling, not a reply.
    await bubble.trigger('pointerdown', at(10))
    await bubble.trigger('pointermove', at(30, 140))
    await bubble.trigger('pointerup', at(30, 140))
    expect(w.text()).not.toContain('Antwort an')
    expect(w.find('[data-testid=reply-bar]').exists()).toBe(false)
    await bubble.trigger('pointerdown', at(10))
    await bubble.trigger('pointermove', at(40))
    await bubble.trigger('pointermove', at(90))
    await bubble.trigger('pointerup', at(90))
    await bubble.trigger('click')
    expect(w.find('[data-testid=reply-bar]').exists()).toBe(true)
    expect(w.find('[data-testid=reaction-bar]').exists()).toBe(false)
  })

  it('a swipe over a picture replies and does not open it', async () => {
    rows = [message('foto', { type: 'image', body: null, media_path: 'co/foto/p.jpg', media_status: 'ready' })]
    const w = open()
    await flushPromises()
    const bubble = w.find('#wa-foto [data-testid=bubble]')
    const at = (x: number) => ({ pointerType: 'touch', pointerId: 1, clientX: x, clientY: 100 })
    await bubble.trigger('pointerdown', at(10))
    await bubble.trigger('pointermove', at(40))
    await bubble.trigger('pointermove', at(90))
    await bubble.trigger('pointerup', at(90))
    await w.find('#wa-foto [aria-label="Foto vergrößern"]').trigger('click')
    await flushPromises()
    expect(w.find('[data-testid=reply-bar]').exists()).toBe(true)
    expect(document.querySelector('[data-testid=viewer-draw]')).toBeNull()
    expect(document.querySelector('[role=dialog] img')).toBeNull()
  })

  it('answers a picture with a drawing on it, quoting the picture', async () => {
    rows = [message('foto', { type: 'image', body: null, media_path: 'co/foto/p.jpg', media_status: 'ready' })]
    const calls: string[] = []
    const ctx = new Proxy({}, { get: (_, k) => (...args: unknown[]) => { calls.push(`${String(k)}:${args.length}`) }, set: () => true })
    const getContext = vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(ctx as any)
    const toBlob = HTMLCanvasElement.prototype.toBlob
    HTMLCanvasElement.prototype.toBlob = function (cb: BlobCallback) { cb(new Blob(['jpg'], { type: 'image/jpeg' })) }
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue({ blob: async () => new Blob(['img']) } as Response)
    Object.defineProperty(HTMLImageElement.prototype, 'decode', { configurable: true, value: () => Promise.resolve() })
    Object.defineProperty(HTMLImageElement.prototype, 'naturalWidth', { configurable: true, get: () => 400 })
    Object.defineProperty(HTMLImageElement.prototype, 'naturalHeight', { configurable: true, get: () => 300 })
    answer = b => (b.action === 'media' ? saved(b, { type: 'image' }) : { data: { ok: true }, error: null })
    const w = open()
    await flushPromises()
    // From the picture's own view.
    await w.find('#wa-foto [aria-label="Foto vergrößern"]').trigger('click')
    await flushPromises()
    await new DOMWrapper(document.querySelector('[data-testid=viewer-draw]')!).trigger('click')
    await flushPromises()
    expect(document.querySelector('[data-testid=markup-editor]')).not.toBeNull()
    const send = new DOMWrapper(document.querySelector('[data-testid=markup-send]')!)
    expect(send.attributes('disabled')).toBeDefined()

    const canvas = document.querySelector('[data-testid=markup-canvas]') as HTMLCanvasElement
    canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: 400, height: 300 }) as DOMRect
    const c = new DOMWrapper(canvas)
    await new DOMWrapper(document.querySelector('[aria-label="Pfeil"]')!).trigger('click')
    // A tap is no arrow.
    await c.trigger('pointerdown', { pointerId: 1, clientX: 50, clientY: 50 })
    await c.trigger('pointerup', { pointerId: 1, clientX: 51, clientY: 50 })
    expect(send.attributes('disabled')).toBeDefined()
    await c.trigger('pointerdown', { pointerId: 1, clientX: 300, clientY: 250 })
    await c.trigger('pointermove', { pointerId: 1, clientX: 200, clientY: 150 })
    await c.trigger('pointerup', { pointerId: 1, clientX: 200, clientY: 150 })
    expect(send.attributes('disabled')).toBeUndefined()
    // Pick the arrow, delete it, take that back, do it again, take it back once more.
    const button = (label: string) => new DOMWrapper(document.querySelector(`[data-testid=markup-editor] [aria-label="${label}"]`)!)
    await button('Auswählen').trigger('click')
    await c.trigger('pointerdown', { pointerId: 1, clientX: 20, clientY: 20 })
    await c.trigger('pointerup', { pointerId: 1, clientX: 20, clientY: 20 })
    expect(document.querySelector('[data-testid=markup-delete]')).toBeNull()
    await c.trigger('pointerdown', { pointerId: 1, clientX: 250, clientY: 200 })
    await c.trigger('pointerup', { pointerId: 1, clientX: 250, clientY: 200 })
    await new DOMWrapper(document.querySelector('[data-testid=markup-delete]')!).trigger('click')
    expect(send.attributes('disabled')).toBeDefined()
    await button('Rückgängig').trigger('click')
    expect(send.attributes('disabled')).toBeUndefined()
    await button('Wiederholen').trigger('click')
    expect(send.attributes('disabled')).toBeDefined()
    await button('Rückgängig').trigger('click')
    expect(button('Wiederholen').attributes('disabled')).toBeUndefined()
    // Dragging it moves it; one step back puts it where it was.
    await c.trigger('pointerdown', { pointerId: 1, clientX: 250, clientY: 200 })
    await c.trigger('pointermove', { pointerId: 1, clientX: 270, clientY: 220 })
    await c.trigger('pointerup', { pointerId: 1, clientX: 270, clientY: 220 })
    expect(button('Wiederholen').attributes('disabled')).toBeDefined()
    await new DOMWrapper(document.querySelector('[data-testid=markup-editor] input')!).setValue('Hier drücken')
    await send.trigger('submit')
    await flushPromises()

    expect(document.querySelector('[data-testid=markup-editor]')).toBeNull()
    expect(uploads).toHaveLength(1)
    const media = sends.find(s => s.action === 'media')
    expect(media).toMatchObject({ type: 'image', mime_type: 'image/jpeg', file_name: 'drawing.jpg', text: 'Hier drücken', reply_to_message_id: 'foto' })
    expect(calls.filter(x => x.startsWith('lineTo')).length).toBeGreaterThanOrEqual(3)
    getContext.mockRestore()
    HTMLCanvasElement.prototype.toBlob = toBlob
    fetchSpy.mockRestore()
  })

  it('repeats a lost send with the same client_id and shows it once', async () => {
    vi.useFakeTimers()
    const w = open()
    await vi.advanceTimersByTimeAsync(1)
    let lost = true
    answer = b => (b.action !== 'text' ? { data: {}, error: null } : lost ? offline : saved(b))
    await type(w, 'Moin')
    await vi.advanceTimersByTimeAsync(1)
    expect(w.text()).toContain('Moin')
    lost = false
    await vi.advanceTimersByTimeAsync(2_100)
    const ids = sends.filter(s => s.action === 'text').map(s => s.client_id)
    expect(ids).toHaveLength(2)
    expect(ids[0]).toBe(ids[1])
    expect(w.text().match(/Moin/g)).toHaveLength(1)
    vi.useRealTimers()
  })

  it('a refused message stays visible and can be thrown away', async () => {
    const w = open()
    await flushPromises()
    answer = b => (b.action === 'text' ? { data: null, error: { name: 'FunctionsHttpError', context: new Response('{"error":"window_closed"}', { status: 409 }) } } : { data: {}, error: null })
    await type(w, 'zu spät')
    await flushPromises()
    expect(w.text()).toContain('Nicht gesendet')
    await w.find('[data-testid="problem-line"]').trigger('click')
    expect(w.text()).toContain('Die 24 Stunden zum Antworten sind vorbei.')
    await w.findAll('button').find(b => b.text() === 'Löschen')!.trigger('click')
    expect(w.text()).not.toContain('zu spät')
  })

  it('asks before repeating a message that may have arrived', async () => {
    rows = [message('hallo'), message('u', { direction: 'out', status: 'unknown' })]
    const w = open()
    await flushPromises()
    window.confirm = () => false
    await w.find('[data-testid="problem-line"]').trigger('click')
    const button = () => w.findAll('button').find(b => b.text() === 'Erneut senden')!
    await button().trigger('click')
    expect(sends.some(s => s.action === 'retry')).toBe(false)
    window.confirm = () => true
    answer = b => (b.action === 'retry' ? saved(b, { id: 'u' }) : { data: {}, error: null })
    await w.find('[data-testid="problem-line"]').trigger('click')
    await button().trigger('click')
    await flushPromises()
    expect(sends.at(-1)).toEqual({ action: 'retry', message_id: 'u', seen_message_id: 'u' })
  })

  it('uploads a file once and treats "already exists" as done', async () => {
    const w = open()
    await flushPromises()
    uploadError = { statusCode: '409', message: 'The resource already exists' }
    answer = b => (b.action === 'media' ? saved(b, { type: 'document' }) : { data: {}, error: null })
    const file = new File(['x'], 'Büro Plan.PDF', { type: 'application/pdf' })
    ;(w.findComponent({ name: 'MessageComposer' }).vm as any).$emit('files', [file], 'bitte')
    await flushPromises()
    const media = sends.find(s => s.action === 'media')
    expect(media).toMatchObject({ type: 'document', file_name: 'Büro Plan.PDF', text: 'bitte', path: `co/outgoing/${media.client_id}/file.pdf` })
    expect(uploads).toEqual([media.path])
  })

  it('offers no input when the window is closed or WhatsApp is off', async () => {
    expect(open(iso(25 * 60)).find('textarea').exists()).toBe(false)
    expect(open(iso(5), false).find('textarea').exists()).toBe(false)
    // The exact closing time, not only how long is left.
    const closes = new Date(Date.parse(iso(21 * 60)) + 24 * 3600_000).toLocaleTimeString('de', { hour: '2-digit', minute: '2-digit' })
    expect(open(iso(21 * 60)).text()).toMatch(new RegExp(`Fenster schließt um (.*, )?${closes} \\(noch (3 Std\\. 0|2 Std\\. 59) Min\\.\\)`))
  })

  it('writes again after 24 hours only with a template, and says it costs money', async () => {
    const tpl = {
      name: 'rueckmeldung', language: 'de', category: 'utility', params: ['1'], named: false,
      header: null, body: 'Hallo {{1}}, wir melden uns.', footer: null, buttons: [], supported: true,
    }
    answer = b => (b.action === 'templates'
      ? { data: { templates: [tpl] }, error: null }
      : b.action === 'template'
        ? { data: { message: message('t1', { direction: 'out', type: 'template', status: 'sent', body: 'Hallo Maria, wir melden uns.', wa_timestamp: iso(0) }) }, error: null }
        : { data: { ok: true }, error: null })
    const w = open(iso(30 * 60))
    await flushPromises()
    expect(w.text()).toContain('kostet bei Meta Geld')
    expect(w.text()).toMatch(/Maria hat zuletzt am .+ geschrieben/)
    await w.findAll('button').find(b => b.text() === 'Vorlage wählen')!.trigger('click')
    await flushPromises()
    const dialog = w.find('[role=dialog]')
    expect(dialog.text()).toContain('etwa 5 Cent')
    // One approved template is picked by itself; the customer's name is suggested.
    expect(dialog.text()).toContain('Hallo Maria, wir melden uns.')
    await dialog.findAll('button').find(b => b.text() === 'Kostenpflichtig senden')!.trigger('click')
    await flushPromises()
    expect(sends.at(-1)).toMatchObject({ action: 'template', conversation_id: 'c', name: 'rueckmeldung', language: 'de', params: ['Maria'] })
    expect(w.find('[role=dialog]').exists()).toBe(false)
    expect(w.text()).toContain('Vorlage')
    expect(w.text()).toContain('Hallo Maria, wir melden uns.')
  })

  it('shows a typing colleague as a bubble and a reading one above the field', () => {
    presence = [
      { conversation_id: 'c', user_id: 'ben', name: 'Ben Beispiel', state: 'typing', at: 900 },
      { conversation_id: 'c', user_id: 'steven', name: 'Steven', state: 'viewing', at: 900 },
    ]
    const w = open()
    expect(w.find('[data-testid=typing-bubble]').text()).toContain('Ben schreibt …')
    expect(w.find('[data-testid=readers]').text()).toContain('Steven liest mit')
    presence = [{ conversation_id: 'c', user_id: 'me', name: 'Ich', state: 'typing', at: 900 }]
    expect(open().find('[data-testid=typing-bubble]').exists()).toBe(false)
  })

  describe('a colleague replies while I am writing', () => {
    const reply = message('bens', { direction: 'out', status: 'sent', sent_by: 'ben', body: 'Ist schon erledigt', wa_timestamp: iso(0) })
    async function held() {
      const w = open()
      await flushPromises()
      answer = b => (b.action !== 'text' ? { data: {}, error: null } : b.seen_message_id === 'hallo'
        ? { data: null, error: { name: 'FunctionsHttpError', context: new Response(JSON.stringify({ error: 'newer_reply', message: reply }), { status: 409 }) } }
        : saved(b))
      await type(w, 'Kommt morgen')
      await flushPromises()
      expect(w.text()).toContain('hat inzwischen geantwortet. Deine Nachricht wurde nicht gesendet.')
      expect(w.text()).toContain('„Ist schon erledigt“')
      expect(sends.filter(s => s.action === 'text')).toHaveLength(1)
      return w
    }
    const click = (w: any, label: string) => w.findAll('button').find((b: any) => b.text() === label)!.trigger('click')

    it('send anyway repeats the same message, now knowing the reply', async () => {
      const w = await held()
      await click(w, 'Trotzdem senden')
      await flushPromises()
      const [first, second] = sends.filter(s => s.action === 'text')
      expect(second).toEqual({ ...first, seen_message_id: 'bens' })
      expect(w.text()).not.toContain('hat inzwischen geantwortet')
    })

    it('do not send gives the text back', async () => {
      const w = await held()
      await click(w, 'Nicht senden')
      await flushPromises()
      expect((w.find('textarea').element as HTMLTextAreaElement).value).toBe('Kommt morgen')
      expect(sends.filter(s => s.action === 'text')).toHaveLength(1)
    })
  })

  it('asks before a failed message goes out after a colleague\'s reply', async () => {
    rows = [message('f', { direction: 'out', status: 'failed', body: 'alt', sent_by: 'me' })]
    const w = open()
    await flushPromises()
    answer = b => (b.action !== 'retry' ? { data: {}, error: null } : b.seen_message_id === 'f'
      ? { data: null, error: { name: 'FunctionsHttpError', context: new Response(JSON.stringify({ error: 'newer_reply', message: message('bens', { direction: 'out', status: 'sent', body: 'Schon gelöst', sent_by: 'ben' }) }), { status: 409 }) } }
      : saved(b, { id: 'f' }))
    const again = async () => {
      if (!w.findAll('button').some((b: any) => b.text() === 'Erneut senden')) await w.find('[data-testid="problem-line"]').trigger('click')
      await w.findAll('button').find((b: any) => b.text() === 'Erneut senden')!.trigger('click')
    }
    const ask = vi.fn(() => false)
    vi.stubGlobal('confirm', ask)
    await again()
    await flushPromises()
    expect(ask).toHaveBeenCalledWith(expect.stringContaining('Schon gelöst'))
    expect(sends.filter(s => s.action === 'retry')).toHaveLength(1)
    ask.mockReturnValue(true)
    await again()
    await flushPromises()
    expect(sends.at(-1)).toEqual({ action: 'retry', message_id: 'f', seen_message_id: 'bens' })
  })

  it('keeps a draft per chat', async () => {
    const w = open()
    await w.find('textarea').setValue('halb fertig')
    w.unmount()
    const again = open()
    await flushPromises()
    expect(again.find('textarea').element.value).toBe('halb fertig')
  })

  it('makes valid ids without HTTPS', () => {
    expect(randomUuid()).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  })
})
