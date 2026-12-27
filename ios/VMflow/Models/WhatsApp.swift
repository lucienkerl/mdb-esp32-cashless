import Foundation

// WhatsApp chat models and rules, no I/O. The rules are a 1:1 port of the web's
// `app/lib/whatsapp.ts` with the same test cases (HostTests/WhatsApp) — change
// both together. Server contract: docs/integrations/whatsapp.md.

// MARK: - Models

enum WAMessageType: String, Codable {
    case text, image, video, audio, voice, document, sticker, location, contacts, template, unsupported

    /// A type a newer server knows must not break the whole chat.
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unsupported
    }
}

enum WASendStatus: String, Decodable {
    case sending, sent, delivered, read, played, failed, unknown
}

enum WADirection: String, Decodable { case inbound = "in", outbound = "out" }
enum WAMediaStatus: String, Decodable { case pending, ready, failed }

/// Ids are the server's lowercase UUID strings: storage paths and `client_id`
/// are compared as text there, and `UUID.uuidString` is uppercase.
struct WAConversation: Decodable, Identifiable, Equatable {
    enum Status: String, Decodable { case open, done }

    let id: String
    var channelId: String
    var waUserId: String?
    var waId: String?
    var username: String?
    var profileName: String?
    var customName: String?
    var machineId: String?
    var status: Status = .open
    var unreadCount: Int = 0
    /// Put back on unread by a member; cleared when somebody opens the chat.
    var markedUnread = false
    var lastMessageAt: Date?
    var lastMessagePreview: String?
    var lastMessageType: WAMessageType?
    var lastMessageDirection: WADirection?
    var lastInboundAt: Date?

    static let selectColumns = """
        id, channel_id, wa_user_id, wa_id, username, profile_name, custom_name, machine_id, status, unread_count, marked_unread, \
        last_message_at, last_message_preview, last_message_type, last_message_direction, last_inbound_at
        """

    enum CodingKeys: String, CodingKey {
        case id, username, status
        case channelId = "channel_id"
        case waUserId = "wa_user_id"
        case waId = "wa_id"
        case profileName = "profile_name"
        case customName = "custom_name"
        case machineId = "machine_id"
        case unreadCount = "unread_count"
        case markedUnread = "marked_unread"
        case lastMessageAt = "last_message_at"
        case lastMessagePreview = "last_message_preview"
        case lastMessageType = "last_message_type"
        case lastMessageDirection = "last_message_direction"
        case lastInboundAt = "last_inbound_at"
    }
}

extension WAConversation {
    /// Unread messages, or put back on unread by somebody in the team.
    var isUnread: Bool { unreadCount > 0 || markedUnread }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        channelId = try c.decode(String.self, forKey: .channelId)
        waUserId = try c.decodeIfPresent(String.self, forKey: .waUserId)
        waId = try c.decodeIfPresent(String.self, forKey: .waId)
        username = try c.decodeIfPresent(String.self, forKey: .username)
        profileName = try c.decodeIfPresent(String.self, forKey: .profileName)
        customName = try c.decodeIfPresent(String.self, forKey: .customName)
        machineId = try c.decodeIfPresent(String.self, forKey: .machineId)
        status = try c.decode(Status.self, forKey: .status)
        unreadCount = try c.decode(Int.self, forKey: .unreadCount)
        markedUnread = try c.decodeIfPresent(Bool.self, forKey: .markedUnread) ?? false
        lastMessageAt = try c.timestamp(.lastMessageAt)
        lastMessagePreview = try c.decodeIfPresent(String.self, forKey: .lastMessagePreview)
        lastMessageType = try c.decodeIfPresent(WAMessageType.self, forKey: .lastMessageType)
        lastMessageDirection = try c.decodeIfPresent(WADirection.self, forKey: .lastMessageDirection)
        lastInboundAt = try c.timestamp(.lastInboundAt)
    }
}

struct WAMessage: Decodable, Identifiable, Equatable {
    let id: String
    var conversationId: String
    var wamid: String?
    var clientId: String?
    var direction: WADirection
    var type: WAMessageType
    var body: String?
    var replyToWamid: String?
    var reactionIn: String?
    var reactionOut: String?
    var mediaPath: String?
    var playbackPath: String?
    var thumbPath: String?
    var mimeType: String?
    var fileName: String?
    var fileSize: Int?
    var durationMs: Int?
    var mediaStatus: WAMediaStatus?
    var status: WASendStatus?
    var errorCode: Int?
    var errorText: String?
    var sentBy: String?
    var waTimestamp: Date
    var createdAt: Date
    var payload: WAJSON?

    static let selectColumns = """
        id, conversation_id, wamid, client_id, direction, type, body, reply_to_wamid, reaction_in, reaction_out, \
        media_path, playback_path, thumb_path, mime_type, file_name, file_size, duration_ms, media_status, \
        status, error_code, error_text, sent_by, wa_timestamp, created_at, payload
        """

    enum CodingKeys: String, CodingKey {
        case id, wamid, direction, type, body, status, payload
        case conversationId = "conversation_id"
        case clientId = "client_id"
        case replyToWamid = "reply_to_wamid"
        case reactionIn = "reaction_in"
        case reactionOut = "reaction_out"
        case mediaPath = "media_path"
        case playbackPath = "playback_path"
        case thumbPath = "thumb_path"
        case mimeType = "mime_type"
        case fileName = "file_name"
        case fileSize = "file_size"
        case durationMs = "duration_ms"
        case mediaStatus = "media_status"
        case errorCode = "error_code"
        case errorText = "error_text"
        case sentBy = "sent_by"
        case waTimestamp = "wa_timestamp"
        case createdAt = "created_at"
    }
}

extension WAMessage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        conversationId = try c.decode(String.self, forKey: .conversationId)
        wamid = try c.decodeIfPresent(String.self, forKey: .wamid)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId)
        direction = try c.decode(WADirection.self, forKey: .direction)
        type = try c.decode(WAMessageType.self, forKey: .type)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        replyToWamid = try c.decodeIfPresent(String.self, forKey: .replyToWamid)
        reactionIn = try c.decodeIfPresent(String.self, forKey: .reactionIn)
        reactionOut = try c.decodeIfPresent(String.self, forKey: .reactionOut)
        mediaPath = try c.decodeIfPresent(String.self, forKey: .mediaPath)
        playbackPath = try c.decodeIfPresent(String.self, forKey: .playbackPath)
        thumbPath = try c.decodeIfPresent(String.self, forKey: .thumbPath)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        fileSize = try c.decodeIfPresent(Int.self, forKey: .fileSize)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        mediaStatus = try c.decodeIfPresent(WAMediaStatus.self, forKey: .mediaStatus)
        status = try c.decodeIfPresent(WASendStatus.self, forKey: .status)
        errorCode = try c.decodeIfPresent(Int.self, forKey: .errorCode)
        errorText = try c.decodeIfPresent(String.self, forKey: .errorText)
        sentBy = try c.decodeIfPresent(String.self, forKey: .sentBy)
        payload = try c.decodeIfPresent(WAJSON.self, forKey: .payload)
        createdAt = try c.timestamp(.createdAt) ?? Date()
        waTimestamp = try c.timestamp(.waTimestamp) ?? createdAt
    }
}

/// Who in the team has a chat open or is typing.
/// An approved message template, as `whatsapp-send` `templates` lists it.
struct WATemplate: Decodable, Identifiable, Equatable {
    let name: String
    let language: String
    let category: String
    let params: [String]
    let header: String?
    let body: String
    let footer: String?
    let buttons: [String]
    let supported: Bool

    var id: String { "\(name)/\(language)" }
}

struct WAPresence: Equatable {
    enum State: String, Decodable { case viewing, typing, left }

    let conversationId: String
    let userId: String
    var name: String
    var state: State
    /// Local clock: when this was true. Never the server's time, clocks differ.
    var at: Date
}

/// Customer-supplied JSON (`payload`), read defensively.
enum WAJSON: Decodable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([WAJSON]), object([String: WAJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([WAJSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: WAJSON].self)) }
    }

    subscript(key: String) -> WAJSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    var number: Double? { if case .number(let v) = self { return v } else { return nil } }
    /// Empty counts as missing.
    var text: String? { if case .string(let v) = self, !v.isEmpty { return v } else { return nil } }
    var items: [WAJSON] { if case .array(let v) = self { return v } else { return [] } }
}

private extension KeyedDecodingContainer {
    /// Parsed here, not by a decoder strategy: rows arrive through PostgREST,
    /// realtime and edge functions, whose decoders disagree about dates.
    func timestamp(_ key: Key) throws -> Date? {
        try decodeIfPresent(String.self, forKey: key).flatMap(WhatsApp.parseTimestamp)
    }
}

// MARK: - Rules

enum WhatsApp {
    /// The reaction bar, as in WhatsApp itself (web `QUICK_REACTIONS`, Android `WhatsAppLogic.QUICK_REACTIONS`).
    static let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    /// Behind the "+" of the reaction bar.
    static let moreReactions = [
        "✅", "👌", "👏", "🙌", "🎉", "🔥", "💯", "💪", "😊", "😁", "😍", "🥳",
        "😅", "🤔", "👀", "🤝", "👋", "🤷", "😴", "😡", "❌", "⚠️", "⭐", "💚",
    ]
    /// A double tap gives this one, or takes it back.
    static let quickReaction = "👍"

    static let window: TimeInterval = 24 * 60 * 60
    static let maxText = 4096
    static let maxCaption = 1024
    /// What the upload accepts. The worker shrinks images and videos to Meta's own limits.
    static let maxUploadBytes = 100 * 1024 * 1024
    static let maxVoiceMs = 15 * 60 * 1000

    // MARK: 24-hour window

    /// Seconds left to answer freely; 0 = closed, only the customer can reopen it.
    static func windowLeft(_ lastInboundAt: Date?, now: Date = Date()) -> TimeInterval {
        guard let lastInboundAt else { return 0 }
        return min(window, max(0, lastInboundAt.timeIntervalSince(now) + window))
    }

    enum WindowNotice { case none, closing, closed }

    /// Only mention the window when it matters: closed, or less than 4 h left.
    static func windowNotice(_ left: TimeInterval) -> WindowNotice {
        if left <= 0 { return .closed }
        return left < 4 * 60 * 60 ? .closing : .none
    }

    // MARK: Conversations

    static func conversationName(_ c: WAConversation) -> String {
        func filled(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
        return filled(c.customName) ?? filled(c.profileName) ?? filled(c.username).map { "@\($0)" }
            ?? filled(c.waId).map(formatPhone) ?? "WhatsApp"
    }

    enum Filter: String, CaseIterable, Identifiable {
        case open, unread, done, all
        var id: String { rawValue }
    }

    /// "Open" also shows a done chat that has unread messages. Newest first.
    static func filterConversations(_ list: [WAConversation], _ filter: Filter, query: String = "") -> [WAConversation] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digits = q.filter { $0.isASCII && $0.isNumber }
        // "0170 …" is how people type a number stored as 49170…
        let number = String(digits.drop { $0 == "0" })
        return list
            .filter { c in
                switch filter {
                case .open where c.status != .open && !c.isUnread: return false
                case .unread where !c.isUnread: return false
                case .done where c.status != .done: return false
                default: break
                }
                if q.isEmpty { return true }
                if [c.customName, c.profileName, c.username, c.lastMessagePreview]
                    .contains(where: { $0?.lowercased().contains(q) ?? false }) { return true }
                guard digits.count >= 3, let waId = c.waId, !waId.isEmpty else { return false }
                return number.isEmpty || waId.contains(number)
            }
            .sorted {
                let a = $0.lastMessageAt ?? .distantPast, b = $1.lastMessageAt ?? .distantPast
                return a == b ? $0.id < $1.id : a > b
            }
    }

    static func unreadChats(_ list: [WAConversation]) -> Int {
        list.filter(\.isUnread).count
    }

    // MARK: Messages

    /// Merges loaded pages, realtime rows and locally shown sends into one
    /// ordered list. Same id or same client id = same message; `incoming`
    /// wins, so the server's row replaces the local placeholder.
    static func mergeMessages(_ current: [WAMessage], _ incoming: [WAMessage]) -> [WAMessage] {
        let ids = Set(incoming.map(\.id))
        let clientIds = Set(incoming.compactMap(\.clientId))
        return (current.filter { !ids.contains($0.id) && !($0.clientId.map(clientIds.contains) ?? false) } + incoming)
            .sorted {
                if $0.waTimestamp != $1.waTimestamp { return $0.waTimestamp < $1.waTimestamp }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id < $1.id
            }
    }

    enum DeliveryState { case none, waiting, sent, delivered, read, failed, unknown }

    /// What the user sees under an own message.
    static func deliveryState(_ status: WASendStatus?) -> DeliveryState {
        switch status {
        case nil: return .none
        case .sending: return .waiting
        case .sent: return .sent
        case .delivered: return .delivered
        case .read, .played: return .read
        case .failed: return .failed
        case .unknown: return .unknown
        }
    }

    /// Outside the window trying again cannot help; a template needs no window.
    static func canRetry(_ m: WAMessage, windowOpen: Bool) -> Bool {
        m.direction == .outbound && (windowOpen || m.type == .template) && (m.status == .failed || m.status == .unknown)
    }

    // MARK: Chat layout

    /// Messages of one side close together form a run: tight spacing, one
    /// corner, the colleague's name only above the first.
    static func continuesRun(_ previous: WAMessage?, _ message: WAMessage) -> Bool {
        guard let previous, previous.direction == message.direction,
              Calendar.current.isDate(previous.waTimestamp, inSameDayAs: message.waTimestamp),
              message.waTimestamp.timeIntervalSince(previous.waTimestamp) < 5 * 60 else { return false }
        return message.direction == .inbound || previous.sentBy == message.sentBy
    }

    /// "+49 170 0000004": WhatsApp sends the number as digits only.
    static func formatPhone(_ waId: String) -> String {
        let digits = waId.filter(\.isNumber)
        guard digits.count > 6 else { return "+" + digits }
        let ccLength = digits.hasPrefix("1") || digits.hasPrefix("7") ? 1 : 2
        let cc = digits.prefix(ccLength)
        let rest = digits.dropFirst(ccLength)
        return "+\(cc) \(rest.prefix(3)) \(rest.dropFirst(3))"
    }

    // MARK: Templates

    /// Meta's category decides the price: marketing costs about twice as much.
    enum CostTier { case utility, marketing, authentication }

    static func templateCostTier(_ category: String) -> CostTier {
        switch category {
        case "marketing": .marketing
        case "authentication": .authentication
        default: .utility
        }
    }

    /// The text the customer will see, with the values filled in (empty ones left as {{…}}).
    static func templatePreview(_ t: WATemplate, _ values: [String]) -> String {
        let regex = try! NSRegularExpression(pattern: #"\{\{\s*([A-Za-z0-9_]+)\s*\}\}"#)
        let ns = t.body as NSString
        var body = ""
        var last = 0
        for match in regex.matches(in: t.body, range: NSRange(location: 0, length: ns.length)) {
            body += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let key = ns.substring(with: match.range(at: 1))
            let value = t.params.firstIndex(of: key).flatMap { $0 < values.count ? values[$0] : nil }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            body += value.isEmpty ? ns.substring(with: match.range) : value
            last = match.range.location + match.range.length
        }
        body += ns.substring(from: last)
        return [t.header, body, t.footer].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Newest message of the customer: what "read up to here" refers to.
    static func lastInboundId(_ messages: [WAMessage]) -> String? {
        var last: WAMessage?
        for m in messages where m.direction == .inbound && (last.map { m.createdAt >= $0.createdAt } ?? true) { last = m }
        return last?.id
    }

    /// The file to play or show: the converted one when there is one.
    static func playablePath(_ m: WAMessage) -> String? { m.playbackPath ?? m.mediaPath }

    /// Newest message as the server counts: what `seen_message_id` refers to.
    static func newestId(_ messages: [WAMessage]) -> String? {
        messages.max { $0.createdAt < $1.createdAt }?.id
    }

    /// A colleague has written since this message was sent.
    static func colleagueReplied(after message: WAMessage, in messages: [WAMessage], me: String?) -> Bool {
        messages.contains {
            $0.direction == .outbound && $0.status != .failed && $0.sentBy != me && $0.createdAt > message.createdAt
        }
    }

    // MARK: Who else is here

    static let presenceBeat: TimeInterval = 20
    static let typingBeat: TimeInterval = 5
    static let typingIdle: TimeInterval = 8
    private static let viewingFor: TimeInterval = 45
    private static let typingFor: TimeInterval = 12

    /// Colleagues in this chat right now, those typing first.
    static func activeColleagues(_ list: [WAPresence], in conversationId: String, me: String?, now: Date = Date()) -> [WAPresence] {
        list
            .filter { $0.conversationId == conversationId && $0.userId != me && $0.state != .left && now.timeIntervalSince($0.at) < viewingFor }
            .map { p in
                guard p.state == .typing, now.timeIntervalSince(p.at) >= typingFor else { return p }
                var p = p
                p.state = .viewing
                return p
            }
            .sorted {
                if $0.state != $1.state { return $0.state == .typing }
                return $0.name.localizedCompare($1.name) == .orderedAscending
            }
    }

    /// Whom to name: those typing if there are any, otherwise those who have the chat open.
    static func presenceLabel(_ active: [WAPresence]) -> (state: WAPresence.State, names: [String])? {
        guard let first = active.first, first.state != .left else { return nil }
        return (first.state, active.filter { $0.state == first.state }.map(\.name))
    }

    // MARK: Attachments

    /// GIF and SVG are no photos for WhatsApp; audio files go out as documents.
    static func mediaKind(_ mimeType: String) -> WAMessageType {
        let type = mimeType.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if type.hasPrefix("image/"), type != "image/gif", type != "image/svg+xml" { return .image }
        return type.hasPrefix("video/") ? .video : .document
    }

    /// Storage object name: ASCII only, the real name travels in `file_name`.
    static func uploadName(_ fileName: String) -> String {
        guard let r = fileName.range(of: #"\.[A-Za-z0-9]{1,8}$"#, options: .regularExpression) else { return "file" }
        return "file" + fileName[r].lowercased()
    }

    static func uploadPath(companyId: String, clientId: String, fileName: String) -> String {
        "\(companyId)/outgoing/\(clientId)/\(uploadName(fileName))"
    }

    // MARK: Display

    /// 75_000 → "1:15"
    static func formatDuration(_ ms: Int?) -> String {
        let s = max(0, Int((Double(ms ?? 0) / 1000).rounded()))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// 1_536 → "1.5 KB"; `decimal` is the locale's separator.
    static func formatBytes(_ bytes: Int?, decimal: String = ".") -> String {
        guard let bytes, bytes > 0 else { return "" }
        if bytes < 1024 { return "\(bytes) B" }
        let mb = Double(bytes) / 1024 / 1024
        let (n, unit) = mb >= 1 ? (mb, "MB") : (Double(bytes) / 1024, "KB")
        let tenths = Int((n * 10).rounded())
        if n >= 10 { return "\(Int(n.rounded())) \(unit)" }
        return (tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10)\(decimal)\(tenths % 10)") + " \(unit)"
    }

    struct Location: Equatable {
        let latitude: Double, longitude: Double
        let name: String?, address: String?
    }

    /// Customer-supplied: nil unless the coordinates are real numbers on Earth.
    static func messageLocation(_ payload: WAJSON?) -> Location? {
        guard let lat = payload?["latitude"]?.number, let lon = payload?["longitude"]?.number,
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return Location(latitude: lat, longitude: lon, name: payload?["name"]?.text, address: payload?["address"]?.text)
    }

    struct Contact: Equatable { let name: String, phones: [String] }

    static func messageContacts(_ payload: WAJSON?) -> [Contact] {
        (payload?["contacts"]?.items ?? [])
            .map { c in
                Contact(name: c["name"]?["formatted_name"]?.text ?? "",
                        phones: (c["phones"]?.items ?? []).compactMap { $0["phone"]?.text })
            }
            .filter { !$0.name.isEmpty || !$0.phones.isEmpty }
    }

    struct TextPart: Equatable { let text: String, href: String? }

    private static let linkRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>"]+"#, options: .caseInsensitive)
    private static let linkTail = CharacterSet(charactersIn: ".,;:!?)]}'*_~")

    /// Splits text into plain parts and http(s) links, so nothing is rendered as markup.
    static func linkParts(_ text: String) -> [TextPart] {
        var out: [TextPart] = []
        var at = text.startIndex
        for match in linkRegex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            var url = Substring(text[range])
            while let last = url.unicodeScalars.last, linkTail.contains(last) { url.unicodeScalars.removeLast() }
            if range.lowerBound > at { out.append(TextPart(text: String(text[at..<range.lowerBound]), href: nil)) }
            out.append(TextPart(text: String(url), href: String(url)))
            at = url.endIndex
        }
        if at < text.endIndex { out.append(TextPart(text: String(text[at...]), href: nil)) }
        return out
    }

    // MARK: iOS only

    /// Postgres timestamp with up to microseconds, "2026-12-26T12:00:00.123456+00:00".
    static func parseTimestamp(_ text: String) -> Date? {
        var plain = text.replacingOccurrences(of: " ", with: "T")
        var fraction = 0.0
        if let r = plain.range(of: #"\.\d+"#, options: .regularExpression) {
            fraction = Double("0" + plain[r]) ?? 0
            plain.removeSubrange(r)
        }
        return isoFormatter.date(from: plain)?.addingTimeInterval(fraction)
    }

    private static let isoFormatter = ISO8601DateFormatter()

    /// A file name from outside that is safe to use on disk and to share.
    static func safeFileName(_ name: String?, fallbackExtension ext: String?) -> String {
        let bad = CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.illegalCharacters)
        // Bidi controls can make "exe.pdf" out of "fdp.exe".
        let bidi = CharacterSet(charactersIn: "\u{200E}"..."\u{200F}")
            .union(CharacterSet(charactersIn: "\u{202A}"..."\u{202E}")).union(CharacterSet(charactersIn: "\u{2066}"..."\u{2069}"))
        var clean = String(String.UnicodeScalarView((name ?? "").unicodeScalars.filter { !bidi.contains($0) }
            .map { bad.contains($0) ? "_" : $0 }))
        clean = String(clean.drop { $0 == "." || $0 == " " })
        let suffix = (clean as NSString).pathExtension
        var base = String((clean as NSString).deletingPathExtension.prefix(60))
        if base.isEmpty { base = "file" }
        let end = suffix.isEmpty ? (ext ?? "") : String(suffix.prefix(10))
        return end.isEmpty ? base : "\(base).\(end)"
    }

    /// Only formats that cannot run anything are previewed in the app; the rest is shared.
    static func canPreview(fileName: String) -> Bool {
        ["pdf", "txt", "csv", "jpg", "jpeg", "png", "heic", "gif", "webp", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
         "pages", "numbers", "key", "rtf", "mp4", "mov", "m4a", "mp3", "wav", "vcf"]
            .contains((fileName as NSString).pathExtension.lowercased())
    }

    /// Statuses arrive over two ways (answer and realtime): an answer that was
    /// overtaken must not turn "delivered" back into "sent".
    static func isOutdated(_ incoming: WAMessage, than current: WAMessage) -> Bool {
        func rank(_ s: WASendStatus?) -> Int {
            switch s {
            case nil, .unknown: return 0
            case .sending: return 1
            case .sent: return 2
            case .delivered: return 3
            case .read: return 4
            case .played: return 5
            case .failed: return 6
            }
        }
        return incoming.wamid != nil && incoming.wamid == current.wamid && rank(incoming.status) < rank(current.status)
    }
}

// MARK: - Message info

/// What `whatsapp_message_info` answers: exact times and who in the team read
/// a message. Same rules as web `infoTimeline` / `infoReaders` in
/// `app/lib/whatsapp.ts`.
struct WAMessageInfo: Decodable {
    struct Member: Decodable, Identifiable {
        let userId: String
        let name: String
        let readAt: String?
        var id: String { userId }
        enum CodingKeys: String, CodingKey { case userId = "user_id", name, readAt = "read_at" }
    }

    let id: String
    let direction: String
    let waTimestamp: String
    let createdAt: String
    let status: String?
    let statusTimes: [String: String]?
    let errorText: String?
    let sentBy: String?
    let members: [Member]

    enum CodingKeys: String, CodingKey {
        case id, direction, status, members
        case waTimestamp = "wa_timestamp", createdAt = "created_at", statusTimes = "status_times"
        case errorText = "error_text", sentBy = "sent_by"
    }

    struct Event: Identifiable {
        /// customerSent, received, written, sent, delivered, read, played, failed, unknown
        let kind: String
        let at: Date
        var id: String { kind }
    }

    private static let statusOrder = ["sent", "delivered", "read", "played", "failed", "unknown"]

    var timeline: [Event] {
        let date = { (s: String?) in s.flatMap(WhatsApp.parseTimestamp) }
        if direction == "in" {
            return [("customerSent", waTimestamp), ("received", createdAt)]
                .compactMap { kind, text in date(text).map { Event(kind: kind, at: $0) } }
        }
        var out: [Event] = []
        if let at = date(createdAt) { out.append(Event(kind: "written", at: at)) }
        for kind in Self.statusOrder {
            if let at = date(statusTimes?[kind]) { out.append(Event(kind: kind, at: at)) }
        }
        return out
    }

    /// Read earliest first; not yet read with oneself first, then by name.
    func readers(me: String?) -> (read: [Member], notYet: [Member]) {
        let read = members.filter { $0.readAt != nil }
            .sorted { (WhatsApp.parseTimestamp($0.readAt!) ?? .distantPast) < (WhatsApp.parseTimestamp($1.readAt!) ?? .distantPast) }
        let notYet = members.filter { $0.readAt == nil }
            .sorted { a, b in
                if (a.userId == me) != (b.userId == me) { return a.userId == me }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        return (read, notYet)
    }
}
