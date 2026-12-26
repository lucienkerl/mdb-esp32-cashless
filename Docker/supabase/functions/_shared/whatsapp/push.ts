/** Wording of the push for an incoming WhatsApp message. */
import type { Locale } from '../notification-i18n.ts'
import type { MessageType } from './parse.ts'

const LABELS: Record<Locale, Record<Exclude<MessageType, 'text'>, string>> = {
  en: {
    image: 'Photo', video: 'Video', audio: 'Audio', voice: 'Voice message', document: 'Document',
    sticker: 'Sticker', location: 'Location', contacts: 'Contact', unsupported: 'New message',
  },
  de: {
    image: 'Foto', video: 'Video', audio: 'Audio', voice: 'Sprachnachricht', document: 'Dokument',
    sticker: 'Sticker', location: 'Standort', contacts: 'Kontakt', unsupported: 'Neue Nachricht',
  },
  fr: {
    image: 'Photo', video: 'Vidéo', audio: 'Audio', voice: 'Message vocal', document: 'Document',
    sticker: 'Sticker', location: 'Position', contacts: 'Contact', unsupported: 'Nouveau message',
  },
  nl: {
    image: 'Foto', video: 'Video', audio: 'Audio', voice: 'Spraakbericht', document: 'Document',
    sticker: 'Sticker', location: 'Locatie', contacts: 'Contact', unsupported: 'Nieuw bericht',
  },
}

const ICONS: Record<Exclude<MessageType, 'text'>, string> = {
  image: '📷', video: '🎥', audio: '🎵', voice: '🎤', document: '📄',
  sticker: '💟', location: '📍', contacts: '👤', unsupported: '💬',
}

const MAX_PREVIEW = 160

export function pushBody(
  message: { type: MessageType; body: string | null; fileName: string | null },
  locale: Locale,
): string {
  const text = (message.body ?? message.fileName ?? '').trim()
  // By code point, so an emoji is never cut in half.
  const chars = Array.from(text)
  const preview = chars.length > MAX_PREVIEW ? `${chars.slice(0, MAX_PREVIEW).join('')}…` : text
  if (message.type === 'text') return preview
  const label = `${ICONS[message.type]} ${LABELS[locale][message.type]}`
  return preview ? `${label}: ${preview}` : label
}
