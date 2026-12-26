# WhatsApp im Posteingang – Umsetzungsplan (Web, iOS, Android)

> **Für ausführende Agenten:** Aufgabe für Aufgabe umsetzen, Schritte über die Checkboxen (`- [ ]`) nachhalten. Jede Phase ist ein eigener PR und für sich lauffähig.

**Ziel:** Kunden schreiben per WhatsApp, das Team liest und antwortet gemeinsam im VMflow-Posteingang, mit zuverlässigem Push und mit Sprachnachrichten, Bildern und Videos, die auf iPhone, Android und im Web gleich gut funktionieren. Kein Haupthandy, kein 3CX für WhatsApp.

**Architektur:** Offizielle WhatsApp Cloud API. Eine Edge Function nimmt Webhooks an und speichert sofort in Postgres. Ein neuer Container `whatsapp-worker` (Deno + ffmpeg) lädt und wandelt Medien. Die Clients lesen über PostgREST/Realtime mit RLS und senden über eine Edge Function. Push läuft über das vorhandene `notifyUsers`.

**Nicht enthalten:** Telefonie (separat, z. B. sipgate), Massen- und Marketingnachrichten, Gruppen, WhatsApp-Anrufe, Chatbots, Import alter 3CX-Chats.

---

## 1. Ausgangslage im Repo

| Bereich | Vorhanden | Lücke |
|---|---|---|
| Web | `pages/inbox/index.vue` (Störung, Feedback, Wunsch), Web-Push, Einstellungsmatrix | Chat |
| iOS | `InboxView`, `InboxViewModel`, `NotificationService`, APNs, App-Badge | Chat, Mikrofon |
| Android | keine Entsprechung | **Posteingang, Push, Benachrichtigungseinstellungen, Chat** |
| Backend | `_shared/notify.ts`, `_shared/inbox-notify.ts`, FCM-Versand in `_shared/web-push.ts`, `register-push` nimmt `platform: 'android'` an | WhatsApp, Medienumwandlung, privater Bucket |

Drei Stellen im vorhandenen FCM-Versand müssen vor dem ersten Android-Push geändert werden (`sendFcmNotification`):

1. `click_action: 'FLUTTER_NOTIFICATION_CLICK'` passt zu keinem Intent-Filter der nativen App. Ein Tipp auf die Nachricht würde sie nicht öffnen.
2. Es fehlen `priority: 'high'`, `channel_id` und `tag`.
3. Jede `INVALID_ARGUMENT`-Antwort gilt als abgelaufener Token. Ein Fehler in unserem Payload würde so gültige Geräte austragen.

## 2. Feste Vorgaben

- Migrationen nur neu anlegen, nie vorhandene ändern. Alles additiv, alte App-Versionen laufen weiter.
- Kein `supabase db reset`; lokal `supabase migration up`.
- Neue Texte in `en`, `de`, `fr`, `nl` (Web, Android) und in `Localizable.xcstrings` (iOS).
- WhatsApp ist pro Firma **standardmäßig aus**. Ohne Konfiguration sieht niemand neue Oberfläche.
- Zugangsdaten verlassen den Server nie: kein `select` für `authenticated`, nicht in Logs.
- Reine Logik (24-Stunden-Fenster, Statusreihenfolge, Gruppierung) entsteht in `app/lib/whatsapp.ts` und wird mit denselben Testfällen nach iOS und Android übertragen, wie bei `orderSuggestion`.
- Graph-API-Version als eine Konstante (Stand der Prüfung: v27.0).

## 3. Funktionsumfang, für alle drei Clients gleich

| Funktion | Web | iOS | Android |
|---|---|---|---|
| Chatliste mit Suche, ungelesen, offen/erledigt | ✓ | ✓ | ✓ |
| Text, Antwort mit Zitat, Reaktion | ✓ | ✓ | ✓ |
| Bild und Video ansehen und senden | ✓ | ✓ | ✓ |
| Sprachnachricht abspielen (1×/1,5×/2×, vorspulen) | ✓ | ✓ | ✓ |
| Sprachnachricht aufnehmen, anhören, verwerfen, senden | ✓ | ✓ | ✓ |
| Dokument öffnen und senden | ✓ | ✓ | ✓ |
| Standort, Kontakt, Sticker anzeigen | ✓ | ✓ | ✓ |
| Status: wartet, gesendet, zugestellt, gelesen, Fehler + erneut | ✓ | ✓ | ✓ |
| Automat zuordnen und von dort zum Automaten springen | ✓ | ✓ | ✓ |
| Hinweis auf das 24-Stunden-Fenster | ✓ | ✓ | ✓ |
| Push mit Sprung in den Chat | ✓ | ✓ | ✓ |
| Störungen, Feedback, Wünsche im selben Posteingang | vorhanden | vorhanden | **neu** |
| Benachrichtigungsmatrix (Ereignis × Kanal) | vorhanden | vorhanden | **neu** |
| WhatsApp-Zugang einrichten (Admin) | ✓ | – | – |

Die Einrichtung bleibt bewusst nur im Web: Sie ist einmalig und braucht ohnehin das Meta-Portal.

## 4. Datenfluss

```
Kunde → Meta → whatsapp-webhook → Postgres → Realtime → Web/iOS/Android
                     │                └→ notifyUsers('whatsapp') → APNs / FCM / Web Push
                     └→ Medien-Job → whatsapp-worker → ffmpeg → Storage (privat)

Client → whatsapp-send → Nachricht "queued"
            ├ Text/Reaktion: sofort an Meta
            └ Medien: Upload in Storage → Job → whatsapp-worker → Meta
```

**Warum ein eigener Container:** Edge Functions sind auf 150 MB Speicher und kurze CPU-Zeit begrenzt (`functions/main/index.ts`), eingehende Medien dürfen aber bis zu 100 MB groß sein, und ffmpeg gibt es dort nicht. WhatsApp verlangt für echte Sprachnachrichten Ogg/Opus mono; Handys und Browser nehmen je nach Plattform AAC oder WebM auf. Umgekehrt ist Ogg/Opus auf älteren iPhones nicht verlässlich abspielbar. Der Worker erzeugt deshalb eine M4A/AAC-Fassung für alle Clients.

**Push wartet nicht auf Medien.** Er geht raus, sobald die Nachricht gespeichert ist („🎤 Sprachnachricht“).

## 5. Regeln, die aus der WhatsApp-API folgen

| Verhalten von Meta | Umsetzung |
|---|---|
| Wiederholt fehlgeschlagene Webhooks bis zu 7 Tage, kein Nachladen möglich | `200` erst nach dem Speichern; bei DB-Fehler `500` |
| Doppelte, gebündelte und vertauschte Zustellungen | `UNIQUE (channel_id, wamid)`; jeder Eintrag einzeln; Push nur bei echtem Insert |
| Status kommt durcheinander | Rang sent < delivered < read < played, nie rückwärts; `failed` wird nicht durch ein spätes `sent` ersetzt |
| Telefonnummer kann fehlen (Nutzernamen), stattdessen `user_id` (BSUID) | Beide IDs speichern, zuerst über `user_id` suchen, dann über `wa_id`; `system.previous_user_id` führt Chats zusammen |
| Medien-ID aus Webhooks gilt 7 Tage, die URL 5 Minuten | URL erst im Job holen; Wiederholung mit Abstand, bis 7 Tage um sind |
| 24 Stunden ab letzter Kundennachricht, sonst Fehler 131047 | Eingabe sperren und erklären; der Server prüft ebenfalls |
| Limits beim Senden: Bild 5 MB, Video/Audio 16 MB (H.264/AAC), Dokument 100 MB | Bilder im Client verkleinern, Video im Worker umwandeln, sonst klare Meldung |
| Seit 1.10.2026 kosten Antworten ab 1.001 pro Monat und Nummer | Monatszähler in den Einstellungen |

## 6. Datenmodell

Migration `Docker/supabase/migrations/<timestamp>_whatsapp_inbox.sql`:

| Tabelle | Wichtige Spalten | Zugriff |
|---|---|---|
| `whatsapp_channels` | `company_id`, `phone_number_id` UNIQUE, `waba_id`, `display_phone_number`, `enabled`, `retention_days`, `last_webhook_at` | Mitglieder lesen, Admins ändern über Function |
| `whatsapp_secrets` | `channel_id` PK, `access_token`, `app_secret`, `verify_token`, `token_expires_at` | nur `service_role` |
| `whatsapp_conversations` | `company_id`, `channel_id`, `wa_user_id`, `wa_id`, `username`, `profile_name`, `custom_name`, `machine_id` (ON DELETE SET NULL), `status` open/done, `unread_count`, `last_message_at`, `last_message_preview`, `last_inbound_at` | Mitglieder lesen |
| `whatsapp_messages` | `company_id`, `conversation_id`, `channel_id`, `wamid`, `client_id`, `direction`, `type`, `body`, `reply_to_wamid`, `reaction_in`, `reaction_out`, `media_path`, `playback_path`, `thumb_path`, `mime_type`, `file_name`, `file_size`, `duration_ms`, `media_status`, `status`, `error_code`, `error_text`, `sent_by`, `wa_timestamp`, `payload` | Mitglieder lesen |
| `whatsapp_early_statuses` | Status, die schneller ankamen als unsere eigene Buchung | nur `service_role` |
| `whatsapp_jobs` | `message_id`, `kind` download/send, `attempts`, `next_attempt_at`, `locked_until` | nur `service_role` |

Eindeutigkeit: `(channel_id, wamid)`, `(client_id)`, dazu partielle Indizes auf `(channel_id, wa_user_id)` und `(channel_id, wa_id)`.

RPCs (jeweils `SET search_path = ''`, Rechte ausdrücklich vergeben):

- `whatsapp_ingest_message(...)` – legt Chat und Nachricht in einer Transaktion an, liefert `inserted`. Ein erledigter Chat wird wieder offen.
- `whatsapp_apply_status(...)` – setzt den Status nach obiger Rangfolge.
- `whatsapp_claim_jobs(limit)` – `FOR UPDATE SKIP LOCKED`, mit Ablauf der Sperre.
- `whatsapp_mark_read(conversation_id, up_to_message_id)` – für Mitglieder. Zählt nur bis zur gesehenen Nachricht, damit gleichzeitig eintreffende ungelesen bleiben.
- `whatsapp_update_conversation(conversation_id, status, machine_id, custom_name)` – für Mitglieder; prüft, dass der Automat zur Firma gehört.
- `whatsapp_purge()` (Phase 2, zusammen mit dem Worker) – täglich per pg_cron, löscht nach `retention_days`; die Dateien löscht der Worker.

Mitglieder dürfen antworten, auch in der Rolle `viewer`. „Gelesen“ gilt für das Team gemeinsam, passend zu einem geteilten Postfach.

**Storage:** privater Bucket `whatsapp-media`, Pfad `{company_id}/{message_id}/…`, Uploads unter `{company_id}/outgoing/{client_id}/…`. RLS vergleicht den ersten Ordner mit `my_company_id()`. Clients nutzen kurzlebige signierte URLs. `FILE_SIZE_LIMIT` in `docker-compose.yml` steigt von 50 auf 100 MiB, sonst scheitern große Dokumente; ein vorgeschalteter Reverse-Proxy muss das ebenfalls erlauben.

---

## Phase 0 – Zugang bei Meta (macht ihr, ohne Code)

- [ ] Meta-App mit WhatsApp anlegen, Testnummer aktivieren, eure beiden Handys als Empfänger eintragen.
- [ ] Systemnutzer mit `whatsapp_business_messaging` und `whatsapp_business_management` anlegen. Ablaufdatum des Tokens notieren.
- [ ] Klären, wem Meta-App und WhatsApp-Konto der jetzigen 3CX-Nummer gehören.
- [ ] Firebase-Projekt für `de.kerlhandel.app` anlegen; Dienstkonto-JSON kommt als `FCM_SERVICE_ACCOUNT_JSON` auf den Server.

Phasen 1 bis 3 können vorher starten, weil sie gegen aufgezeichnete Beispiel-Payloads getestet werden.

## Phase 1 – Backend: Empfang und Text

**Neu:** Migration, `Docker/supabase/tests/whatsapp_inbox.test.sql`, `functions/whatsapp-webhook/`, `functions/whatsapp-send/`, `functions/whatsapp-channel/`, `functions/_shared/whatsapp/{types,parse,signature,client,window}.ts` samt Tests
**Ändern:** `supabase/config.toml` (drei `[functions.*]`-Blöcke), `functions/delete-account/index.ts`

- [x] SQL-Test zuerst: Firmentrennung, kein Zugriff auf `whatsapp_secrets`, doppelte `wamid`, vertauschte Status, Chat ohne Telefonnummer, Wechsel der `user_id`, zwei Worker holen nie denselben Job.
- [x] Migration schreiben, mit `run-sql-tests.sh` prüfen.
- [x] `signature.ts`: HMAC-SHA256 über den **rohen** Body mit dem App Secret, zeitkonstanter Vergleich.
- [x] `parse.ts`: text, image, video, audio (`voice`), document, sticker, location, contacts, reaction, button, system, unsupported. Unbekanntes wird als `unsupported` gespeichert, nie verworfen.
- [x] `whatsapp-webhook?channel=<uuid>`: `GET` beantwortet die Prüfung, `POST` prüft Signatur und `phone_number_id`, speichert, legt Medien-Jobs an und löst Push aus. Ein Push-Fehler ändert die `200` nicht.
- [x] `whatsapp-send`: Mitgliedschaft prüfen, Fenster prüfen, Nachricht mit `client_id` anlegen, senden. Dieselbe `client_id` sendet nie zweimal. Bei Zeitüberschreitung gilt „Versand unklar“, ohne automatische Wiederholung.
- [x] `whatsapp-channel` (Admin): speichern, Verbindung testen, abschalten, Geheimnisse nur als „gesetzt/nicht gesetzt“ melden.
- [x] Automat erkennen: Die Aushänge schreiben „Hallo, ich habe ein Problem am %machine%.“ Kommt genau ein Automatenname der Firma in der ersten Nachricht vor (längster Treffer gewinnt), wird er gesetzt; bei Mehrdeutigkeit bleibt er leer.
- [x] `delete-account`: WhatsApp-Dateien der Firma mitlöschen.

**Stand 26.12.2026:** umgesetzt und lokal gegen eine nachgebaute Meta-Schnittstelle getestet. Offen ist der Test mit der echten Testnummer (Phase 0).

**Fertig, wenn:** eine Nachricht an die Testnummer genau einmal in der DB steht und eine Antwort per `curl` ankommt.

## Phase 2 – Medien-Worker

**Neu:** `Docker/whatsapp-worker/{Dockerfile,main.ts,transcode.ts,*.test.ts}`
**Ändern:** `docker-compose.yml`, `update.sh` (bauen und neu starten, auch bei Änderungen an `_shared/whatsapp/`), `DEV.md`, `PROD.md`

- [x] `FILE_SIZE_LIMIT` auf 100 MiB anheben (`docker-compose.yml`, `config.toml`).
- [x] Image mit Deno und ffmpeg, kein veröffentlichter Port, Healthcheck. `_shared/whatsapp/` read-only einbinden, wie `mcp-bridge` seine Spec.
- [x] Download gestreamt auf Platte, Größe und SHA-256 prüfen, Upload in Storage.
- [x] Audio eingehend: Original plus M4A/AAC und Dauer. Video: Vorschaubild. HEVC und andere Formate zusätzlich nach H.264.
- [x] Senden: Audio nach Ogg/Opus mono mit `voice: true`, Video nach H.264/AAC bis 16 MB, danach Media-Upload und Nachricht.
- [x] ffmpeg mit fester Argumentliste ohne Shell, Zeitlimit, nur mit lokalen Dateien (`-protocol_whitelist file`), höchstens zwei gleichzeitig.
- [x] Wiederholung mit wachsendem Abstand; danach `media_status = failed` mit Knopf „Erneut laden“.
- [x] War beim Absturz ein Versand schon begonnen, wird er „unklar“ statt doppelt gesendet.
- [x] Tests mit kurzen echten Dateien: Ogg/Opus, WebM/Opus, M4A, HEVC-Video, defekte Datei.

**Fertig, wenn:** eine WhatsApp-Sprachnachricht als M4A vorliegt und eine M4A-Aufnahme auf dem Testhandy als Sprachnachricht mit Mikrofonsymbol ankommt.

## Phase 3 – Push für alle Plattformen

**Ändern:** `_shared/web-push.ts`, `_shared/inbox-notify.ts`, `_shared/notification-i18n.ts`, `app/lib/notificationSettings.ts`, `public/sw.js`, iOS `NotificationService.swift`

- [x] Neuer Ereignistyp `whatsapp` in der Matrix (Push an, E-Mail aus). Keine Migration nötig.
- [x] Titel = Kundenname, Text = Vorschau, bei Medien der Typ in der Sprache des Empfängers. `data`: `type`, `conversation_id`, `message_id`.
- [x] Die drei FCM-Punkte aus Abschnitt 1 beheben, mit Test für den erzeugten Payload.
- [x] Jede Nachricht meldet sich, Chats werden gruppiert: iOS `thread-id`, Android `tag` je Nachricht plus `group` je Chat, Web `tag` je Nachricht. Der heutige Web-`tag` ist nur der Ereignistyp und würde ältere Meldungen ersetzen.
- [x] `getOpenInboxCount` zählt ungelesene Chats mit, gleich in iOS `refreshBadge()`.
- [x] Klick öffnet `/inbox?conversation=<id>` bzw. den Chat in der App.

## Phase 4 – Web

**Neu:** `app/lib/whatsapp.ts` + Test, `useWhatsApp.ts`, `components/inbox/{ConversationList,ChatView,MessageBubble,VoicePlayer,VoiceRecorder,Composer}.vue`, `components/settings/WhatsAppCard.vue`
**Ändern:** `pages/inbox/index.vue`, `pages/settings/index.vue`, `AppSidebar.vue` (Zähler), i18n

- [x] Posteingang mit den Bereichen „WhatsApp“ und „Meldungen“; der vorhandene Inhalt bleibt unverändert unter „Meldungen“.
- [x] Ab Tablet-Breite Liste neben Chat, am Handy nacheinander.
- [x] Nachrichten seitenweise laden, Realtime für Neues, bei `useAppResume` Lücken nachladen.
- [x] Aufnahme mit `MediaRecorder` in dem Format, das der Browser anbietet; der Worker wandelt um.
- [x] Entwurf je Chat behalten, Senden sofort anzeigen, Fehler mit „Erneut senden“.
- [x] Einrichtung: Schritte, Webhook-Adresse zum Kopieren, Verbindungstest, letzter Webhook, Token-Ablauf mit Warnung ab 14 Tagen, Monatszähler.

**Fertig, wenn:** sich ein ganzer Dialog mit Text, Bild, Video und Sprachnachricht im Browser führen lässt. Ab hier ist die Testversion nutzbar.

## Phase 5 – iOS

**Neu:** `Models/WhatsApp.swift`, `ViewModels/{ConversationsViewModel,ChatViewModel}.swift`, `Services/{WhatsAppService,VoiceRecorder,AudioPlaybackService}.swift`, `Views/Inbox/Chat/*`, `HostTests/WhatsApp/`
**Ändern:** `InboxView.swift`, `NotificationService.swift`, Navigation (`CompactTabView`, `SidebarNavigationView`), `Info.plist`, `Localizable.xcstrings`, `docs/ios/app-store-privacy-answers.md`

- [x] Umschalter „WhatsApp / Meldungen“ in `InboxView`; auf dem iPad zweispaltig.
- [x] Aufnahme als M4A/AAC, `NSMicrophoneUsageDescription` ergänzen.
- [x] Wiedergabe über eine zentrale `AVPlayer`-Instanz mit Kategorie `.playback`: hörbar trotz Stummschalter, nur eine Nachricht zugleich, Pause bei Anruf.
- [x] Bilder und Videos über `PhotosPicker` und Kamera, Vollbild, Teilen.
- [x] `DeepLink` um `.conversation(UUID)` erweitern, auch beim Kaltstart. Kein Banner für den gerade offenen Chat.
- [x] Nach Rückkehr in den Vordergrund nachladen, weil Realtime im Hintergrund getrennt wird.

## Phase 6 – Android

Android braucht zuerst die Grundlagen, die iOS schon hat. Deshalb drei PRs.

### 6a – Push und Benachrichtigungseinstellungen

**Neu:** `data/PushRepository.kt`, `push/{VMflowMessagingService,NotificationChannels}.kt`, `data/NotificationSettings.kt`, `ui/settings/NotificationSettingsScreen.kt`
**Ändern:** `libs.versions.toml`, `app/build.gradle`, `AndroidManifest.xml`, `VMflowApp.kt`, `MainActivity.kt`, `AuthRepository.kt`, `Navigation.kt`

- [x] `firebase-messaging` einbinden und mit `FirebaseOptions` aus `BuildConfig` starten. Ohne Werte baut und läuft die App weiter, nur ohne Push; so bleibt der CI-Build ohne Geheimnisse möglich.
- [x] Berechtigung `POST_NOTIFICATIONS` ab Android 13 mit kurzer Erklärung anfragen.
- [x] Benachrichtigungskanäle: Kundennachrichten (hoch), Verkäufe, Lager, Automatenstatus, Angebote. Der Server sendet die passende `channel_id`.
- [x] Token nach Anmeldung und in `onNewToken` über `register-push` melden, beim Abmelden **vor** `signOut()` löschen.
- [x] Tipp auf die Meldung öffnet das Ziel, auch beim Kaltstart (`onCreate`) und bei laufender App (`onNewIntent`).
- [x] Matrix Ereignis × Kanal wie auf iOS, inklusive Testnachricht.

Einschränkung: Eine App-Version ist an ein Firebase-Projekt gebunden. Push erreicht sie nur von Servern mit dem passenden Dienstkonto. Andere Betreiber brauchen einen eigenen Build; das gehört in `PROD.md`.

### 6b – Posteingang wie auf iOS

**Neu:** `models/Inbox.kt`, `data/InboxRepository.kt`, `ui/inbox/{InboxScreen,InboxViewModel}.kt`, Tests

- [x] Meldungen aus `machine_feedback` und `product_wishes`, Filter, geprüft/verworfen/wieder öffnen/löschen mit denselben Rechten.
- [x] Zugang über ein Symbol mit Zähler in der Kopfzeile des Dashboards, wie bei Deals. Die Navigationsleiste ist mit fünf Einträgen voll. `fromRouteRoot` ordnet `inbox` dem Dashboard zu.

### 6c – WhatsApp-Chat

**Neu:** `models/WhatsApp.kt`, `data/{WhatsAppRepository,WhatsAppLogic}.kt`, `ui/inbox/chat/{ChatScreen,ChatViewModel,MessageBubble,VoicePlayer,VoiceRecorder,Composer}.kt`, Tests

- [x] Umschalter „WhatsApp / Meldungen“; auf Tablets Liste und Chat nebeneinander (`material3.adaptive` ist schon da).
- [x] Aufnahme mit `MediaRecorder` als M4A/AAC (läuft ab minSdk 26), Berechtigung `RECORD_AUDIO`.
- [x] Wiedergabe von Audio und Video mit Media3/ExoPlayer, mit Audiofokus und Pause bei Anruf.
- [x] Bilder und Videos über den Android Photo Picker, Kamera über den vorhandenen `FileProvider`.
- [x] Bei `ON_RESUME` nachladen. `clientFlow` beobachten statt den Client festzuhalten.
- [x] R8-Release-Build prüfen, nicht nur Debug.
- [ ] Datensicherheitsangaben im Play Store ergänzen (Audio, Fotos, Nachrichten).

## Phase 7 – Alltagstest und Umstellung

- [ ] Eine Woche mit der Testnummer auf iPhone und Android. Testmatrix unten vollständig abhaken.
- [ ] Prüfen, ob die echte Nummer **parallel** in 3CX und VMflow empfangen kann. Laut Meta können mehrere Apps dasselbe WhatsApp-Konto abonnieren; mit eurem Konto ist das noch nicht getestet. Antworten aus 3CX wären in VMflow nicht sichtbar.
- [ ] 3CX-Chats exportieren, Zeitpunkt festlegen, Webhook umstellen, 3CX-WhatsApp abschalten.
- [ ] Rückweg vorher notieren: alte Webhook-Adresse und alter Token.
- [ ] Datenschutzhinweis ergänzen, Auftragsverarbeitung mit Meta und Aufbewahrungsfrist festlegen.
- [x] `CLAUDE.md`, `README.md`, `ARCHITECTURE.md` aktualisieren.

### Testmatrix auf echten Geräten

| Fall | Web | iOS | Android |
|---|---|---|---|
| Push bei geschlossener App, gesperrtem Handy, über Nacht | ☐ | ☐ | ☐ |
| 10 Nachrichten schnell hintereinander, alle gemeldet | ☐ | ☐ | ☐ |
| Sprachnachricht hören: Lautsprecher, Bluetooth, stumm geschaltet | ☐ | ☐ | ☐ |
| Sprachnachricht senden, beim Kunden als solche sichtbar | ☐ | ☐ | ☐ |
| Video von iPhone (HEVC) und Android ansehen und senden | ☐ | ☐ | ☐ |
| Ein Handy offline, das andere arbeitet normal | – | ☐ | ☐ |
| Netz weg beim Senden: nichts doppelt, nichts verloren | ☐ | ☐ | ☐ |
| Server 30 Minuten aus: Nachrichten kommen nach | ☐ | ☐ | ☐ |
| Beide antworten gleichzeitig | ☐ | ☐ | ☐ |

## Später

- Genehmigte Vorlagen, um nach 24 Stunden wieder zu schreiben. Bis dahin hilft ein Anruf, sofern die Nummer bekannt ist.
- Schnellantworten, Zuweisung an Personen, verpasste Anrufe aus der Telefonanlage im Posteingang.

## Reihenfolge und Abhängigkeiten

`1 → 2 → 4` ergibt die nutzbare Testversion im Web. `3` kann nach `1` parallel laufen. `5` und `6c` brauchen `1` bis `3` und die Logik aus `4`. `6a` und `6b` haben auch ohne WhatsApp ihren Nutzen; `6a` braucht nur den FCM-Teil aus `3`.

## Offene Entscheidungen (mit Vorschlag)

| Frage | Vorschlag |
|---|---|
| Wie lange werden Chats aufbewahrt? | 12 Monate, pro Firma einstellbar |
| Lesebestätigung (blaue Haken) an Kunden? | Ja, sobald jemand den Chat öffnet |
| Nachrichtenvorschau auf dem Sperrbildschirm? | Ja; wer das nicht will, schaltet es am Handy ab |

## Noch zu prüfen

- Wie das Zitat einer **eingehenden** Antwort im Webhook aussieht: Auf den gelesenen Seiten ist nur das Zitieren beim Senden beschrieben. In Phase 1 mit der Testnummer aufzeichnen.
- Wie eine eigene Reaktion wieder entfernt wird.
- Wie viele Empfänger die Testnummer erlaubt.
- Ob ein Token ohne Ablaufdatum möglich ist; der Plan geht vom Ablauf aus.

## Quellen

Geprüft am 25.12.2026 in Metas Dokumentation (`developers.facebook.com/documentation/business-messaging/whatsapp/`): `webhooks/overview`, `webhooks/override`, `webhooks/reference/messages/*`, `messages/audio-messages`, `messages/video-messages`, `messages/contextual-replies`, `business-phone-numbers/media`, `business-scoped-user-ids`, `support/error-codes`, `access-tokens`, `pricing`.
