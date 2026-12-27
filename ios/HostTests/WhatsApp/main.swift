import Foundation

// WhatsApp chat rules: same cases as the web's whatsapp.test.ts. Run via ./run.sh.

var failures = 0
var checks = 0

func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String, line: Int = #line) {
    checks += 1
    if actual != expected {
        failures += 1
        print("FAIL [\(label)] line \(line):\n  got      \(actual)\n  expected \(expected)")
    }
}

let H: TimeInterval = 3600
let now = WhatsApp.parseTimestamp("2026-12-26T12:00:00Z")!
func ago(_ s: TimeInterval) -> Date { now.addingTimeInterval(-s) }

func conv(
    _ id: String = "a", waId: String? = nil, username: String? = nil, profile: String? = nil, custom: String? = nil,
    status: WAConversation.Status = .open, unread: Int = 0, at: Date? = nil, preview: String? = nil
) -> WAConversation {
    var c = WAConversation(id: id, channelId: "ch")
    c.waId = waId; c.username = username; c.profileName = profile; c.customName = custom
    c.status = status; c.unreadCount = unread; c.lastMessageAt = at; c.lastMessagePreview = preview
    return c
}

func msg(
    _ id: String = "m", client: String? = nil, _ direction: WADirection = .inbound, status: WASendStatus? = nil,
    at: Date = now, created: Date = now
) -> WAMessage {
    WAMessage(id: id, conversationId: "a", clientId: client, direction: direction, type: .text,
              status: status, waTimestamp: at, createdAt: created)
}

func json(_ text: String) -> WAJSON { try! JSONDecoder().decode(WAJSON.self, from: Data(text.utf8)) }

// ── 24 h window ──────────────────────────────────────────────────────────────

expect(WhatsApp.windowLeft(ago(1 * H), now: now), 23 * H, "counts from the last customer message")
expect(WhatsApp.windowLeft(ago(24 * H), now: now), 0, "closed after 24 h")
expect(WhatsApp.windowLeft(nil, now: now), 0, "never written")
expect(WhatsApp.windowLeft(WhatsApp.parseTimestamp("nonsense"), now: now), 0, "nonsense")
expect(WhatsApp.windowLeft(ago(-5 * H), now: now), 24 * H, "clock behind the server")
expect([23 * H, 4 * H, 4 * H - 0.001, 0].map(WhatsApp.windowNotice), [.none, .none, .closing, .closed], "notice")

// ── conversations ────────────────────────────────────────────────────────────

expect(WhatsApp.conversationName(conv(waId: "49", profile: "P", custom: "Chef")), "Chef", "custom name")
expect(WhatsApp.conversationName(conv(username: "u", profile: "P")), "P", "profile name")
expect(WhatsApp.conversationName(conv(waId: "49", username: "u")), "@u", "username")
expect(WhatsApp.conversationName(conv(waId: "49170")), "+49170", "number")
expect(WhatsApp.conversationName(conv()), "WhatsApp", "nothing known")
expect(WhatsApp.conversationName(conv(waId: "491700000004")), "+49 170 0000004", "number grouped")
expect(WhatsApp.formatPhone("14155550100"), "+1 415 5550100", "one-digit country code")

let list = [
    conv("old", profile: "Erika", at: ago(5 * H)),
    conv("new", waId: "491701234567", unread: 2, at: ago(1 * H)),
    conv("done", status: .done, at: ago(2 * H), preview: "Danke"),
    conv("done-unread", status: .done, unread: 1, at: ago(3 * H)),
]
func ids(_ filter: WhatsApp.Filter, _ query: String = "") -> [String] {
    WhatsApp.filterConversations(list, filter, query: query).map(\.id)
}
expect(ids(.open), ["new", "done-unread", "old"], "open")
expect(ids(.unread), ["new", "done-unread"], "unread")
expect(ids(.done), ["done", "done-unread"], "done")
expect(ids(.all).count, 4, "all")
expect(WhatsApp.unreadChats(list), 2, "unread chats")
var marked = conv("marked", status: .done, at: ago(4 * H))
marked.markedUnread = true
expect(WhatsApp.filterConversations(list + [marked], .unread).map(\.id), ["new", "done-unread", "marked"], "marked counts as unread")
expect(WhatsApp.filterConversations(list + [marked], .open).map(\.id), ["new", "done-unread", "marked", "old"], "marked shows under open")
expect(WhatsApp.unreadChats(list + [marked]), 3, "marked in the counter")
expect(ids(.all, " erika "), ["old"], "search name")
expect(ids(.all, "dank"), ["done"], "search preview")
expect(ids(.all, "0170 123"), ["new"], "search national number")
expect(ids(.all, "+49 170"), ["new"], "search international number")
expect(ids(.all, "000"), ["new"], "only zeros: any number matches")
expect(ids(.all, "xyz"), [], "search nothing")

// ── messages ─────────────────────────────────────────────────────────────────

let local = msg("tmp", client: "c1", .outbound, status: .sending, at: ago(0.010))
let server = msg("s1", client: "c1", .outbound, status: .sent, at: ago(0.005))
let merged = WhatsApp.mergeMessages([local], [server, msg("o", at: ago(1))])
expect(merged.map(\.id), ["o", "s1"], "server row replaces the placeholder")
var read = server
read.status = .read
expect(WhatsApp.mergeMessages(merged, [read]).map(\.status), [nil, .read], "update by id")
expect(WhatsApp.mergeMessages(merged, []), merged, "nothing new")
expect(WhatsApp.mergeMessages([], [msg("b"), msg("a")]).map(\.id), ["a", "b"], "stable order for equal times")

expect([nil, .sending, .sent, .delivered, .read, .played, .failed, .unknown].map(WhatsApp.deliveryState),
       [.none, .waiting, .sent, .delivered, .read, .read, .failed, .unknown], "status")

expect(WhatsApp.canRetry(msg("m", .outbound, status: .failed), windowOpen: true), true, "retry failed")
expect(WhatsApp.canRetry(msg("m", .outbound, status: .unknown), windowOpen: true), true, "retry unknown")
expect(WhatsApp.canRetry(msg("m", .outbound, status: .failed), windowOpen: false), false, "window closed")
expect(WhatsApp.canRetry(msg("m", .outbound, status: .sent), windowOpen: true), false, "sent")
var tpl = msg("m", .outbound, status: .failed); tpl.type = .template
expect(WhatsApp.canRetry(tpl, windowOpen: false), true, "a template needs no window")

// ── runs ─────────────────────────────────────────────────────────────────────

var ben1 = msg("b1", .outbound, at: ago(10 * 60)); ben1.sentBy = "ben"
var ben2 = msg("b2", .outbound, at: ago(8 * 60)); ben2.sentBy = "ben"
var eva = msg("e1", .outbound, at: ago(7 * 60)); eva.sentBy = "eva"
expect(WhatsApp.continuesRun(nil, ben1), false, "first message starts a run")
expect(WhatsApp.continuesRun(ben1, ben2), true, "same colleague, close together")
expect(WhatsApp.continuesRun(ben2, eva), false, "another colleague")
expect(WhatsApp.continuesRun(msg("c1", at: ago(2 * H)), msg("c2", at: now)), false, "too far apart")
expect(WhatsApp.continuesRun(msg("c1", at: ago(60)), msg("c2", at: now)), true, "customer run")
expect(WhatsApp.continuesRun(msg("c1", at: ago(60)), ben2), false, "other side")

// ── templates ────────────────────────────────────────────────────────────────

let template = WATemplate(name: "hallo", language: "de", category: "utility", params: ["1", "2"], header: "Kopf",
                          body: "Hallo {{1}}, {{ 2 }}!", footer: nil, buttons: [], supported: true)
expect(WhatsApp.templatePreview(template, ["Erika", " "]), "Kopf\n\nHallo Erika, {{ 2 }}!", "preview keeps empty values")
expect(WhatsApp.templateCostTier("marketing"), .marketing, "marketing")
expect(WhatsApp.templateCostTier("UTILITY"), .utility, "anything else is utility")

expect(WhatsApp.lastInboundId([]), nil, "no message")
expect(WhatsApp.lastInboundId([
    msg("x", at: ago(0.5), created: ago(0.001)), msg("y", created: ago(0.009)), msg("z", .outbound, status: .sent),
]), "x", "newest received by arrival")

var media = msg()
media.mediaPath = "a"
expect(WhatsApp.playablePath(media), "a", "original file")
media.playbackPath = "b"
expect(WhatsApp.playablePath(media), "b", "converted file")

// ── attachments ──────────────────────────────────────────────────────────────

expect(["image/jpeg", "image/heic", "image/gif", "image/svg+xml", "video/mp4", "audio/mpeg", "application/pdf", ""]
    .map(WhatsApp.mediaKind), [.image, .image, .document, .document, .video, .document, .document, .document], "kind")
expect(WhatsApp.uploadPath(companyId: "co", clientId: "cl", fileName: "Rechnung März.PDF"), "co/outgoing/cl/file.pdf", "path")
expect(WhatsApp.uploadPath(companyId: "co", clientId: "cl", fileName: "../../x"), "co/outgoing/cl/file", "no traversal")

// ── display ──────────────────────────────────────────────────────────────────

expect([75_000, nil, 3_600_000].map(WhatsApp.formatDuration), ["1:15", "0:00", "60:00"], "durations")
expect([500, 1536, 2_097_152, 20_971_520, nil].map { WhatsApp.formatBytes($0) },
       ["500 B", "1.5 KB", "2 MB", "20 MB", ""], "sizes")
expect(WhatsApp.formatBytes(1536, decimal: ","), "1,5 KB", "decimal comma")

expect(WhatsApp.messageLocation(json(#"{"latitude":48.1,"longitude":11.5,"name":"X"}"#)),
       WhatsApp.Location(latitude: 48.1, longitude: 11.5, name: "X", address: nil), "location")
expect(WhatsApp.messageLocation(json(#"{"latitude":"48","longitude":11}"#)), nil, "text is no coordinate")
expect(WhatsApp.messageLocation(json(#"{"latitude":99,"longitude":11}"#)), nil, "not on Earth")
expect(WhatsApp.messageLocation(nil), nil, "no payload")
expect(WhatsApp.messageContacts(json(#"{"contacts":[{"name":{"formatted_name":"Max"},"phones":[{"phone":"+49"},{}]},null,{}]}"#)),
       [WhatsApp.Contact(name: "Max", phones: ["+49"])], "contacts")
expect(WhatsApp.messageContacts(json(#"{"contacts":"x"}"#)), [], "broken contacts")

typealias Part = WhatsApp.TextPart
expect(WhatsApp.linkParts("Siehe https://a.de/x?y=1. Ok"), [
    Part(text: "Siehe ", href: nil), Part(text: "https://a.de/x?y=1", href: "https://a.de/x?y=1"), Part(text: ". Ok", href: nil),
], "link without punctuation")
expect(WhatsApp.linkParts("javascript:alert(1)"), [Part(text: "javascript:alert(1)", href: nil)], "no other scheme")
expect(WhatsApp.linkParts(""), [], "empty")

// ── iOS only ─────────────────────────────────────────────────────────────────

expect(WhatsApp.linkParts("👍 https://a.de/ä) 👍").map(\.text), ["👍 ", "https://a.de/ä", ") 👍"], "link next to emoji")
expect(WhatsApp.parseTimestamp("2026-12-26T12:00:00.25+00:00"), now.addingTimeInterval(0.25), "fraction")
expect(WhatsApp.parseTimestamp("2026-12-26 13:00:00+01:00"), now, "offset")

expect(WhatsApp.safeFileName("../../etc/x.pdf", fallbackExtension: nil), "_.._etc_x.pdf", "slashes")
expect(WhatsApp.safeFileName("a\u{202E}fdp.html", fallbackExtension: "pdf"), "afdp.html", "bidi override")
expect(WhatsApp.safeFileName(nil, fallbackExtension: "pdf"), "file.pdf", "no name")
expect(WhatsApp.safeFileName(".pdf", fallbackExtension: "bin"), "pdf.bin", "only an extension")
expect(["a.pdf", "a.HTML", "a.svg", "a"].map(WhatsApp.canPreview), [true, false, false, false], "preview")

let row = """
{"id":"m1","conversation_id":"c1","wamid":"w","client_id":null,"direction":"in","type":"hologram","body":"Hi",
 "reply_to_wamid":null,"reaction_in":null,"reaction_out":null,"media_path":null,"playback_path":null,"thumb_path":null,
 "mime_type":null,"file_name":null,"file_size":null,"duration_ms":null,"media_status":null,"status":null,
 "error_code":null,"error_text":null,"wa_timestamp":"2026-12-26T12:00:00+00:00",
 "created_at":"2026-12-26T12:00:00.5+00:00","payload":null,"company_id":"co","read_at":null}
"""
let decoded = try! JSONDecoder().decode(WAMessage.self, from: Data(row.utf8))
expect(decoded.type, .unsupported, "unknown type stays visible")
expect(decoded.waTimestamp, now, "timestamp")

var late = server, current = server
late.wamid = "w"; current.wamid = "w"
current.status = .delivered
expect(WhatsApp.isOutdated(late, than: current), true, "overtaken answer")
expect(WhatsApp.isOutdated(current, than: late), false, "newer status")
current.wamid = "older attempt"
expect(WhatsApp.isOutdated(late, than: current), false, "another attempt")

// who else is here (same cases as the web)
func here(_ user: String, _ state: WAPresence.State, age: TimeInterval = 0, _ chat: String = "c") -> WAPresence {
    WAPresence(conversationId: chat, userId: user, name: user, state: state, at: ago(age))
}
func active(_ list: [WAPresence]) -> [WAPresence] { WhatsApp.activeColleagues(list, in: "c", me: "me", now: now) }
expect(active([here("anna", .viewing), here("ben", .typing), here("me", .typing), here("cem", .left), here("dora", .viewing, "other")]).map(\.userId),
       ["ben", "anna"], "active colleagues of this chat, typing first")
expect([0, 11.999, 12, 44.999, 45].map { active([here("ben", .typing, age: $0)]).first?.state },
       [.typing, .typing, .viewing, .viewing, nil], "typing fades to viewing, viewing ends")
var label = WhatsApp.presenceLabel([here("ben", .typing), here("cem", .typing), here("anna", .viewing)])
expect(label?.names, ["ben", "cem"], "names those who type")
expect(label?.state, .typing, "typing")
label = WhatsApp.presenceLabel([here("anna", .viewing)])
expect(label?.names, ["anna"], "else those who look")
expect(label?.state, .viewing, "viewing")
expect(WhatsApp.presenceLabel([]) == nil, true, "nobody")

var question = server, answer = server
question.createdAt = ago(60); answer.createdAt = ago(30)
answer.direction = .outbound; answer.status = .sent; answer.sentBy = "ben"
let early = WAMessage(id: "late-delivery", conversationId: "c", direction: .inbound, type: .text, waTimestamp: ago(3600), createdAt: ago(10))
expect(WhatsApp.newestId([early, question]), "late-delivery", "newest by arrival, not by the customer's time")
expect(WhatsApp.colleagueReplied(after: question, in: [question, answer], me: "me"), true, "colleague replied")
expect(WhatsApp.colleagueReplied(after: question, in: [question, answer], me: "ben"), false, "own reply")
answer.status = .failed
expect(WhatsApp.colleagueReplied(after: question, in: [question, answer], me: "me"), false, "failed reply does not count")

if failures > 0 {
    print("\(failures) of \(checks) checks failed")
    exit(1)
}
print("whatsapp: all \(checks) checks passed")
