import { assertEquals } from 'jsr:@std/assert'
import { parseTemplates, renderTemplate, templateMessage, templateValues } from './templates.ts'

const meta = {
  data: [
    {
      name: 'rueckmeldung', language: 'de', status: 'APPROVED', category: 'UTILITY',
      components: [
        { type: 'HEADER', format: 'TEXT', text: 'Ihre Nachricht' },
        { type: 'BODY', text: 'Hallo {{1}}, hier ist {{2}}. Wir melden uns zu {{1}}.' },
        { type: 'FOOTER', text: 'VMflow' },
        { type: 'BUTTONS', buttons: [{ type: 'QUICK_REPLY', text: 'Danke' }] },
      ],
    },
    { name: 'angebot', language: 'de', status: 'APPROVED', category: 'MARKETING', parameter_format: 'NAMED',
      components: [{ type: 'BODY', text: 'Hi {{vorname}}!' }] },
    { name: 'bild', language: 'de', status: 'APPROVED', category: 'MARKETING',
      components: [{ type: 'HEADER', format: 'IMAGE' }, { type: 'BODY', text: 'x' }] },
    { name: 'link', language: 'en', status: 'APPROVED', category: 'UTILITY',
      components: [{ type: 'BODY', text: 'y' }, { type: 'BUTTONS', buttons: [{ type: 'URL', text: 'Open', url: 'https://a.b/{{1}}' }] }] },
    { name: 'pending', language: 'de', status: 'PENDING', components: [{ type: 'BODY', text: 'z' }] },
  ],
}

Deno.test('approved templates, sorted, with placeholders in order', () => {
  const list = parseTemplates(meta)
  assertEquals(list.map(t => [t.name, t.category, t.supported]), [
    ['angebot', 'marketing', true], ['bild', 'marketing', false],
    ['link', 'utility', false], ['rueckmeldung', 'utility', true],
  ])
  const r = list.find(t => t.name === 'rueckmeldung')!
  assertEquals([r.params, r.named, r.header, r.footer, r.buttons], [['1', '2'], false, 'Ihre Nachricht', 'VMflow', ['Danke']])
})

Deno.test('values are checked and the preview is filled in', () => {
  const r = parseTemplates(meta).find(t => t.name === 'rueckmeldung')!
  assertEquals(templateValues(r, ['Erika']), null)
  assertEquals(templateValues(r, ['Erika', '  ']), null)
  const v = templateValues(r, [' Erika\n', 'Kerl Handel'])!
  assertEquals(v, ['Erika', 'Kerl Handel'])
  assertEquals(renderTemplate(r, v), 'Ihre Nachricht\n\nHallo Erika, hier ist Kerl Handel. Wir melden uns zu Erika.\n\nVMflow')
})

Deno.test('Meta payload, positional and named', () => {
  const [named, , , pos] = parseTemplates(meta)
  assertEquals(templateMessage({ waId: '491701', userId: null }, pos, ['A', 'B']), {
    messaging_product: 'whatsapp', recipient_type: 'individual', to: '491701', type: 'template',
    template: { name: 'rueckmeldung', language: { code: 'de' },
      components: [{ type: 'body', parameters: [{ type: 'text', text: 'A' }, { type: 'text', text: 'B' }] }] },
  })
  const m = templateMessage({ waId: null, userId: 'DE.1' }, named, ['Erika']) as Record<string, any>
  assertEquals([m.recipient, m.template.components[0].parameters[0]],
    ['DE.1', { type: 'text', text: 'Erika', parameter_name: 'vorname' }])
})
