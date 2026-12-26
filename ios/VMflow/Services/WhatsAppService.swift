import Combine
import Foundation
import Supabase
import UIKit

/// A message that has not reached the server yet. Kept on disk until the
/// server confirms it and always repeated with the same `clientId`, so nothing
/// is lost and nothing arrives twice.
struct WAPending: Codable, Identifiable, Equatable {
    enum State: Codable, Equatable {
        case sending
        /// Server error code, nil = no answer (offline, server down).
        case failed(String?)
    }

    let clientId: String
    let conversationId: String
    let type: WAMessageType
    var text: String
    var replyToId: String?
    var replyToWamid: String?
    /// File in `WhatsAppFiles.outgoing`.
    var file: String?
    var fileName: String?
    var mimeType: String?
    var durationMs: Int?
    var uploaded = false
    /// Newest message on screen when the person began this one. If a colleague
    /// has replied since, the server holds it back.
    var seenId: String?
    var newerReply: NewerReply?
    /// "Don't send" was the answer; it waits for "send again" or "delete".
    var isDeclined = false
    let createdAt: Date
    var state: State = .sending

    struct NewerReply: Codable, Equatable {
        var id: String?
        var sentBy: String?
        var text: String?
        var type: WAMessageType = .text
    }

    static let heldBack = State.failed("newer_reply")

    var id: String { clientId }
    /// The person has to decide whether the customer gets this one too.
    var needsDecision: Bool { state == Self.heldBack && !isDeclined }
    var fileURL: URL? { file.map { WhatsAppFiles.outgoing.appendingPathComponent($0) } }

    var message: WAMessage {
        WAMessage(
            id: "local-\(clientId)", conversationId: conversationId, clientId: clientId, direction: .outbound, type: type,
            body: text.isEmpty ? nil : text, replyToWamid: replyToWamid, mimeType: mimeType, fileName: fileName,
            fileSize: fileURL.map(WhatsAppFiles.size), durationMs: durationMs,
            status: state == .sending ? .sending : .failed, waTimestamp: createdAt, createdAt: createdAt
        )
    }
}

/// Error code of `whatsapp-send`, worded for the user.
struct WAError: LocalizedError {
    let code: String?
    /// With `newer_reply`: what the colleague wrote.
    var reply: WAMessage?

    /// Codes of ours, also in a message's `error_text`; anything else there is Meta's English text.
    static func known(_ code: String?) -> String? {
        switch code {
        case "file_too_large": String(localized: "This file is too large for WhatsApp.")
        case "video_too_long": String(localized: "This video is too long for WhatsApp (16 MB at most).")
        case "unsupported_file": String(localized: "This file is damaged or of an unknown type.")
        case "storage_full": String(localized: "The storage for WhatsApp files is full.")
        case "channel_disabled": String(localized: "This WhatsApp number is switched off.")
        default: nil
        }
    }

    var errorDescription: String? {
        if let known = Self.known(code) { return known }
        return switch code {
        case "window_closed": String(localized: "More than 24 hours have passed since the customer's last message. Only they can reopen the chat.")
        case "newer_reply": String(localized: "A colleague replied in the meantime.")
        case "conversation_not_found", "message_not_found": String(localized: "This chat or message no longer exists.")
        case "reply_target_not_found": String(localized: "The quoted message no longer exists.")
        case "file_not_found": String(localized: "This file could not be read.")
        case "text_too_long": String(localized: "This text is too long.")
        case "send_failed": String(localized: "WhatsApp did not accept this.")
        case "templates_unavailable": String(localized: "Meta's templates could not be loaded. Please try again later.")
        case "template_not_found": String(localized: "This template is no longer approved. Please choose another one.")
        case "invalid_params": String(localized: "Please fill in every value of the template.")
        case nil: String(localized: "The server did not answer. Please try again.")
        default: String(localized: "That did not work. Please try again.")
        }
    }
}

/// WhatsApp chats of the signed-in company: list, realtime, sending, files.
/// One shared instance, because sending goes on after a chat is closed.
/// Everything belongs to a `Session`; signing out or another account ends it
/// and removes all of it from the device.
@MainActor
final class WhatsAppService: ObservableObject {
    static let shared = WhatsAppService()

    struct Channel: Decodable, Equatable { let id: String, enabled: Bool }
    struct Machine: Decodable, Identifiable, Equatable { let id: String, name: String? }

    enum MessageChange {
        case upsert(WAMessage)
        case delete(String)
        /// Realtime may have missed something.
        case reload
    }

    @Published private(set) var isAvailable = false
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var conversations: [WAConversation] = []
    @Published private(set) var channels: [Channel] = []
    @Published private(set) var machines: [Machine] = []
    @Published private(set) var outbox: [WAPending] = []
    @Published private(set) var drafts: [String: String] = [:]
    /// Per draft: newest message on screen when it was begun.
    private(set) var draftSeen: [String: String] = [:]
    @Published private(set) var presence: [WAPresence] = []
    /// Colleagues by user id.
    @Published private(set) var names: [String: String] = [:]
    /// Chat a notification tap asked for; the inbox opens it and clears this.
    @Published var requestedConversationId: String?
    /// The chat on screen gets no banner.
    private(set) var visibleConversationId: String?
    private var visibleScreen: ObjectIdentifier?

    let messageChanges = PassthroughSubject<MessageChange, Never>()

    private static let bucket = "whatsapp-media"

    private final class Session {
        let client: SupabaseClient
        let companyId: String
        let userId: String
        let owner: String
        var channel: RealtimeChannelV2?
        var presenceChannel: RealtimeChannelV2?
        /// An older server knows nothing about who is here.
        var hasPresence = true
        /// An older server keeps no read position per member.
        var hasReadMarks = true
        var tasks: [Task<Void, Never>] = []

        init(client: SupabaseClient, companyId: String, userId: String, owner: String) {
            self.client = client
            self.companyId = companyId
            self.userId = userId
            self.owner = owner
        }
    }

    private struct Stored: Codable {
        var owner: String
        var isAvailable: Bool
        var drafts: [String: String]
        var draftSeen: [String: String]
        var outbox: [WAPending]
    }

    private var session: Session?
    private var delivering: Set<String> = []
    private var textQueue: [String: Task<Void, Never>] = [:]
    private var downloads: [String: Task<URL, Error>] = [:]
    private var saveTask: Task<Void, Never>?
    private var lastUnread = 0
    private var isListVisible = false
    private var typingUntil = Date.distantPast
    private var isHoldingTyping = false
    private var presenceTask: Task<Void, Never>?
    private var announced: Set<String> = []
    /// When a row last changed through realtime, so that a list requested
    /// before that does not bring the old version back.
    private var changeCounter = 0
    private var changedAt: [String: Int] = [:]

    private init() {}

    // MARK: - Session

    func start(companyId: UUID) async {
        let client = SupabaseService.shared.client
        guard let user = client.auth.currentUser else { return }
        let company = companyId.uuidString.lowercased()
        let owner = "\(SupabaseService.shared.supabaseURL.absoluteString)|\(user.id.uuidString)|\(company)"
        if let session, session.owner == owner, session.client === client {
            return await refresh()
        }
        endSession()

        let stored = (try? Data(contentsOf: WhatsAppFiles.state)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        if let stored, stored.owner == owner {
            isAvailable = stored.isAvailable
            drafts = stored.drafts
            draftSeen = stored.draftSeen
            outbox = stored.outbox.map { pending in
                var pending = pending
                if pending.state == .sending { pending.state = .failed(nil) }
                return pending
            }
            WhatsAppFiles.emptyTemp()
            WhatsAppFiles.pruneCache()
        } else {
            WhatsAppFiles.wipe()
        }
        session = Session(client: client, companyId: company, userId: user.id.uuidString.lowercased(), owner: owner)
        // A chat opened from a notification may already be waiting.
        messageChanges.send(.reload)
        restartPresence()
        await refresh()
    }

    /// Sign-out, another account or another server: nothing of the chats stays.
    func reset() {
        endSession()
        requestedConversationId = nil
        visibleConversationId = nil
        visibleScreen = nil
        WhatsAppFiles.wipe()
        // The database answers (chat texts) may sit in the shared HTTP cache.
        URLCache.shared.removeAllCachedResponses()
    }

    private func endSession() {
        if let session {
            session.tasks.forEach { $0.cancel() }
            for channel in [session.channel, session.presenceChannel].compactMap({ $0 }) {
                Task { await session.client.realtimeV2.removeChannel(channel) }
            }
        }
        session = nil
        saveTask?.cancel()
        presenceTask?.cancel()
        textQueue.values.forEach { $0.cancel() }
        downloads.values.forEach { $0.cancel() }
        AudioPlaybackService.shared.stop()
        textQueue = [:]; downloads = [:]; delivering = []
        conversations = []; channels = []; machines = []; outbox = []; drafts = [:]; draftSeen = [:]
        presence = []; names = [:]; announced = []; typingUntil = .distantPast; isHoldingTyping = false
        isAvailable = false; isLoading = false; loadFailed = false
        lastUnread = 0; changeCounter = 0; changedAt = [:]
    }

    private func save(soon: Bool = false) {
        guard let session else { return }
        saveTask?.cancel()
        if soon {
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { self.save() }
            }
            return
        }
        let stored = Stored(owner: session.owner, isAvailable: isAvailable, drafts: drafts, draftSeen: draftSeen, outbox: outbox)
        try? JSONEncoder().encode(stored).write(to: WhatsAppFiles.state, options: .atomic)
    }

    // MARK: - Loading

    /// Reloads the list. Also called on resume and after a reconnect, because
    /// realtime misses everything in between.
    func refresh() async {
        guard let s = session else { return }
        if conversations.isEmpty { isLoading = true }
        let startedAt = changeCounter
        do {
            async let channelRows: [Channel] = s.client.from("whatsapp_channels").select("id, enabled")
                .eq("company_id", value: s.companyId).execute().value
            async let machineRows: [Machine] = s.client.from("vendingMachine").select("id, name")
                .eq("company", value: s.companyId).order("name").execute().value
            var rows: [WAConversation] = []
            while rows.count % 1000 == 0, rows.count < 5000 {
                let page: [WAConversation] = try await s.client.from("whatsapp_conversations")
                    .select(WAConversation.selectColumns)
                    .eq("company_id", value: s.companyId)
                    .order("last_message_at", ascending: false, nullsFirst: false).order("id")
                    .range(from: rows.count, to: rows.count + 999)
                    .execute().value
                rows += page
                if page.isEmpty { break }
            }
            let (newChannels, newMachines) = try await (channelRows, machineRows)
            guard s === session else { return }

            let fetched = rows.filter { changedAt[$0.id, default: -1] < startedAt }
            let newer = conversations.filter { changedAt[$0.id, default: -1] >= startedAt }
            conversations = newer + fetched
            channels = newChannels
            machines = newMachines
            loadFailed = false
            isAvailable = channels.contains(where: \.enabled) || !conversations.isEmpty
            save()
            unreadChanged()
            subscribe(s)
            repeatUnsent()
        } catch {
            guard s === session else { return }
            isLoading = false
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            // Servers without this feature have no such tables: no WhatsApp, no error.
            if let code = (error as? PostgrestError)?.code, ["42P01", "PGRST205"].contains(code) {
                isAvailable = false
            } else {
                loadFailed = true
            }
        }
        isLoading = false
    }

    /// Foreground, reconnect or a push: reload the list and the open chat.
    func catchUp() async {
        messageChanges.send(.reload)
        await refresh()
        // The SDK rejoins after a lost connection, but gives up on a refused join.
        if let channel = session?.channel, channel.status == .unsubscribed {
            Task { try? await channel.subscribeWithError() }
        }
    }

    /// A chat from a notification may be newer than the loaded list.
    func ensureLoaded(_ conversationId: String) async {
        guard let s = session, !conversations.contains(where: { $0.id == conversationId }) else { return }
        let rows: [WAConversation]? = try? await s.client.from("whatsapp_conversations")
            .select(WAConversation.selectColumns).eq("id", value: conversationId).eq("company_id", value: s.companyId)
            .limit(1).execute().value
        guard s === session, let row = rows?.first else { return }
        apply(row)
        isAvailable = true
    }

    private func subscribe(_ s: Session) {
        guard s.channel == nil else { return }
        // Own topic per session: `channel()` would hand out one that is just being closed.
        let channel = s.client.realtimeV2.channel("app-whatsapp-\(UUID().uuidString.prefix(8))")
        s.channel = channel
        // Listeners before subscribe(), see RealtimeService.
        let conversationStream = channel.postgresChange(AnyAction.self, schema: "public", table: "whatsapp_conversations")
        let messageStream = channel.postgresChange(AnyAction.self, schema: "public", table: "whatsapp_messages")
        let statusStream = channel.statusChange
        s.tasks = [
            Task { [weak self] in
                for await status in statusStream where status == .subscribed {
                    guard let self, s === self.session else { return }
                    await self.catchUp()
                }
            },
            Task { [weak self] in
                for await action in conversationStream {
                    guard let self, s === self.session else { return }
                    switch action {
                    case .delete(let a):
                        guard let id = a.oldRecord["id"]?.stringValue else { continue }
                        self.touch(id)
                        self.conversations.removeAll { $0.id == id }
                        self.unreadChanged()
                    default:
                        if let row: WAConversation = Self.record(action) { self.apply(row) }
                    }
                }
            },
            Task { [weak self] in
                for await action in messageStream {
                    guard let self, s === self.session else { return }
                    if case .delete(let a) = action {
                        if let id = a.oldRecord["id"]?.stringValue { self.messageChanges.send(.delete(id)) }
                    } else if case .update(let a) = action, a.record["body"] == nil || a.record["payload"] == nil {
                        // Realtime leaves out large columns that did not change;
                        // taking the row as it is would empty a long message.
                        self.messageChanges.send(.reload)
                    } else if let row: WAMessage = Self.record(action) {
                        self.messageChanges.send(.upsert(row))
                        self.settle([row])
                    }
                }
            },
            Task { try? await channel.subscribeWithError() },
        ]
    }

    private static func record<T: Decodable>(_ action: AnyAction) -> T? {
        switch action {
        case .insert(let a): try? a.decodeRecord(decoder: JSONDecoder())
        case .update(let a): try? a.decodeRecord(decoder: JSONDecoder())
        case .delete: nil
        }
    }

    private func touch(_ id: String) {
        changeCounter += 1
        changedAt[id] = changeCounter
    }

    private func apply(_ row: WAConversation) {
        touch(row.id)
        if let index = conversations.firstIndex(where: { $0.id == row.id }) {
            conversations[index] = row
        } else {
            conversations.append(row)
            if !isAvailable { isAvailable = true }
        }
        unreadChanged()
    }

    private func unreadChanged() {
        let unread = WhatsApp.unreadChats(conversations)
        guard unread != lastUnread else { return }
        lastUnread = unread
        Task { await NotificationService.shared.refreshBadge() }
    }

    func machineName(_ id: String?) -> String? {
        id.flatMap { id in machines.first { $0.id == id }?.name }
    }

    func conversation(_ id: String) -> WAConversation? {
        conversations.first { $0.id == id }
    }

    func isChannelEnabled(_ conversation: WAConversation) -> Bool {
        channels.first { $0.id == conversation.channelId }?.enabled ?? true
    }

    // MARK: - Chat

    nonisolated static let pageSize = 50

    /// Newest first in the database, `offset` counts from the newest.
    func messages(_ conversationId: String, offset: Int, limit: Int = pageSize) async throws -> [WAMessage] {
        guard let s = session else { throw CancellationError() }
        let rows: [WAMessage] = try await s.client.from("whatsapp_messages")
            .select(WAMessage.selectColumns)
            .eq("conversation_id", value: conversationId).eq("company_id", value: s.companyId)
            .order("wa_timestamp", ascending: false).order("id")
            .range(from: offset, to: offset + limit - 1)
            .execute().value
        guard s === session else { throw CancellationError() }
        return rows
    }

    /// `screen`: turning an iPad shows the same chat in a new view before the old one is gone.
    func setVisible(_ conversationId: String, _ visible: Bool, screen: ObjectIdentifier) {
        let before = visibleConversationId
        if visible {
            visibleConversationId = conversationId
            visibleScreen = screen
        } else if visibleScreen == screen {
            visibleConversationId = nil
            visibleScreen = nil
        }
        if visibleConversationId != before {
            typingUntil = .distantPast
            restartPresence()
        }
        if visibleConversationId != conversationId, announced.remove(conversationId) != nil {
            let background = UIApplication.shared.beginBackgroundTask(withName: "whatsapp-left")
            Task {
                await beat(conversationId, .left)
                UIApplication.shared.endBackgroundTask(background)
            }
        }
    }

    // MARK: - Who else is here

    var userId: String? { session?.userId }

    func colleagues(in conversationId: String, now: Date = Date()) -> [WAPresence] {
        WhatsApp.activeColleagues(presence, in: conversationId, me: session?.userId, now: now)
    }

    func setListVisible(_ visible: Bool) {
        guard isListVisible != visible else { return }
        isListVisible = visible
        if visibleConversationId == nil { restartPresence() }
    }

    /// On every input; false = the composer is empty.
    func noteTyping(_ typing: Bool) {
        changeTyping { typingUntil = typing ? Date().addingTimeInterval(WhatsApp.typingIdle) : .distantPast }
    }

    /// While recording or choosing a file, where nothing is typed.
    func holdTyping(_ hold: Bool) {
        changeTyping { isHoldingTyping = hold }
    }

    private var isTyping: Bool { isHoldingTyping || typingUntil > Date() }

    private func changeTyping(_ change: () -> Void) {
        let before = isTyping
        change()
        if isTyping != before { restartPresence() }
    }

    /// Tells the others at once and then regularly what happens here, and asks what they do.
    private func restartPresence() {
        presenceTask?.cancel()
        guard session != nil, visibleConversationId != nil || isListVisible else { return }
        presenceTask = Task {
            while !Task.isCancelled {
                let typing = isTyping
                await beat(visibleConversationId, visibleConversationId == nil ? nil : typing ? .typing : .viewing)
                let pause = !typing ? WhatsApp.presenceBeat
                    : isHoldingTyping ? WhatsApp.typingBeat
                    : min(WhatsApp.typingBeat, max(0.1, typingUntil.timeIntervalSinceNow))
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    /// Only a hint, so failures stay silent.
    private func beat(_ conversationId: String?, _ state: WAPresence.State?) async {
        guard let s = session, s.hasPresence else { return }
        struct Row: Decodable {
            let conversation_id: String, user_id: String, name: String, state: WAPresence.State, age_ms: Int
        }
        if let conversationId, state != .left { announced.insert(conversationId) }
        let asked = Date()
        do {
            let rows: [Row] = try await s.client.rpc("whatsapp_presence_update", params: [
                "p_conversation_id": conversationId.map { AnyJSON.string($0) } ?? .null,
                "p_state": state.map { AnyJSON.string($0.rawValue) } ?? .null,
            ]).execute().value
            guard s === session else { return }
            let now = Date()
            // What realtime brought while we asked is newer than the answer.
            let live = presence.filter { $0.at > asked }
            presence = live + rows.map {
                WAPresence(conversationId: $0.conversation_id, userId: $0.user_id, name: $0.name, state: $0.state,
                           at: now.addingTimeInterval(-Double($0.age_ms) / 1000))
            }.filter { row in !live.contains { $0.conversationId == row.conversationId && $0.userId == row.userId } }
            followPresence(s)
        } catch {
            if (error as? PostgrestError)?.code == "PGRST202" { s.hasPresence = false }
        }
    }

    /// On its own channel: an older server without the table must not take the messages down with it.
    private func followPresence(_ s: Session) {
        guard s.presenceChannel == nil else { return }
        let channel = s.client.realtimeV2.channel("app-whatsapp-presence-\(UUID().uuidString.prefix(8))")
        s.presenceChannel = channel
        let stream = channel.postgresChange(AnyAction.self, schema: "public", table: "whatsapp_presence",
                                            filter: .eq("company_id", value: s.companyId))
        s.tasks += [
            Task { [weak self] in
                struct Row: Decodable { let conversation_id: String, user_id: String, name: String, state: WAPresence.State }
                for await action in stream {
                    guard let self, s === self.session else { return }
                    guard let row: Row = Self.record(action), row.user_id != s.userId else { continue }
                    self.presence.removeAll { $0.conversationId == row.conversation_id && $0.userId == row.user_id }
                    self.presence.append(WAPresence(conversationId: row.conversation_id, userId: row.user_id,
                                                    name: row.name, state: row.state, at: Date()))
                }
            },
            Task { try? await channel.subscribeWithError() },
        ]
    }

    /// Names of the colleagues who wrote these messages.
    func loadNames(_ messages: [WAMessage]) async {
        guard let s = session else { return }
        let missing = Set(messages.compactMap(\.sentBy)).subtracting(names.keys).subtracting([s.userId])
        guard !missing.isEmpty else { return }
        struct Row: Decodable { let id: String, first_name: String?, last_name: String?, email: String? }
        let rows: [Row]? = try? await s.client.from("users").select("id, first_name, last_name, email")
            .in("id", values: Array(missing)).execute().value
        guard s === session else { return }
        for row in rows ?? [] {
            let name = [row.first_name, row.last_name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            names[row.id] = name.isEmpty ? row.email : name
        }
    }

    func markRead(_ conversationId: String, upTo messageId: String) async throws {
        struct Body: Encodable { let action = "read", conversation_id: String, up_to_message_id: String }
        try await callSend(Body(conversation_id: conversationId, up_to_message_id: messageId))
    }

    /// How far this member has read, in either direction, for the colleagues'
    /// message info. Only a trace, so failures stay silent.
    func memberSeen(_ messageId: String, in conversationId: String) async {
        guard let s = session, s.hasReadMarks else { return }
        do {
            _ = try await s.client.rpc("whatsapp_member_seen", params: [
                "p_conversation_id": conversationId, "p_up_to_message_id": messageId,
            ]).execute()
        } catch {
            if (error as? PostgrestError)?.code == "PGRST202" { s.hasReadMarks = false }
        }
    }

    /// Exact times and who in the team read a message (the message menu's "Info").
    func messageInfo(_ messageId: String) async throws -> WAMessageInfo {
        guard let s = session else { throw WAError(code: "network") }
        return try await s.client.rpc("whatsapp_message_info", params: ["p_message_id": messageId]).execute().value
    }

    var currentUserId: String? { session?.userId }

    func react(_ message: WAMessage, _ emoji: String) async throws {
        struct Body: Encodable { let action = "reaction", message_id: String, emoji: String }
        try await callSend(Body(message_id: message.id, emoji: emoji))
    }

    /// Sends a message again the server already knows. `seenId`: newest message on
    /// this device; the server refuses with `newer_reply` if a colleague wrote after it.
    func retry(_ message: WAMessage, seenId: String) async throws {
        struct Body: Encodable { let action = "retry", message_id: String, seen_message_id: String }
        messageChanges.send(.upsert(try await callSendForMessage(Body(message_id: message.id, seen_message_id: seenId))))
    }

    /// Meta's approved templates for this chat's number (web `TemplateDialog.vue`).
    func templates(_ conversationId: String) async throws -> [WATemplate] {
        struct Body: Encodable { let action = "templates", conversation_id: String }
        struct List: Decodable { let templates: [WATemplate] }
        return try JSONDecoder().decode(List.self, from: try await callSend(Body(conversation_id: conversationId))).templates
    }

    /// Writes again after the 24 hours; Meta charges it. `seenId`: refused with
    /// `newer_reply` when a colleague wrote after it.
    func sendTemplate(_ template: WATemplate, params: [String], in conversationId: String, seenId: String?) async throws {
        struct Body: Encodable {
            let action = "template"
            let conversation_id: String, client_id: String, name: String, language: String
            let params: [String]
            let seen_message_id: String?
        }
        let message = try await callSendForMessage(Body(
            conversation_id: conversationId, client_id: Self.newId(), name: template.name,
            language: template.language, params: params, seen_message_id: seenId
        ))
        messageChanges.send(.upsert(message))
    }

    func reloadMedia(_ message: WAMessage) async throws {
        try await rpc("whatsapp_retry_media", ["p_message_id": .string(message.id)])
    }

    func update(_ conversationId: String, _ patch: [String: AnyJSON]) async throws {
        try await rpc("whatsapp_update_conversation",
                      ["p_conversation_id": .string(conversationId), "p_patch": .object(patch)])
        // Realtime brings the change too; without it the screen would stay old.
        guard var row = conversation(conversationId) else { return }
        if let status = patch["status"]?.stringValue.flatMap(WAConversation.Status.init) { row.status = status }
        if let machine = patch["machine_id"] { row.machineId = machine.stringValue }
        if let name = patch["custom_name"] { row.customName = name.stringValue }
        if let marked = patch["marked_unread"]?.boolValue { row.markedUnread = marked }
        apply(row)
    }

    private func rpc(_ name: String, _ params: [String: AnyJSON]) async throws {
        guard let s = session else { throw CancellationError() }
        do {
            try await s.client.rpc(name, params: params).execute()
        } catch {
            throw Self.readable(error)
        }
        guard s === session else { throw CancellationError() }
    }

    // MARK: - Drafts

    /// `seenId` counts when the draft begins and is kept until it is sent or emptied.
    func setDraft(_ text: String, for conversationId: String, seenId: String?) {
        let value = text.isEmpty ? nil : text
        guard drafts[conversationId] != value else { return }
        draftSeen[conversationId] = value == nil ? nil : draftSeen[conversationId] ?? seenId
        drafts[conversationId] = value
        save(soon: true)
    }

    /// The messages only appeared after typing had begun.
    func noteSeen(_ seenId: String, in conversationId: String) {
        guard drafts[conversationId] != nil, draftSeen[conversationId] == nil else { return }
        draftSeen[conversationId] = seenId
        save(soon: true)
    }

    func saveNow() { save() }

    // MARK: - Sending

    func sendText(_ text: String, in conversationId: String, replyTo: WAMessage?, seenId: String?) {
        enqueue(WAPending(clientId: Self.newId(), conversationId: conversationId, type: .text, text: text,
                          replyToId: replyTo?.id, replyToWamid: replyTo?.wamid, seenId: seenId, createdAt: Date()))
    }

    /// Takes over the file. Throws when it cannot be kept for sending.
    func sendMedia(
        _ attachment: PreparedAttachment, caption: String, in conversationId: String, replyTo: WAMessage?, seenId: String?
    ) throws {
        let clientId = Self.newId()
        let ext = attachment.file.pathExtension
        let name = ext.isEmpty ? clientId : "\(clientId).\(ext)"
        try FileManager.default.moveItem(at: attachment.file, to: WhatsAppFiles.outgoing.appendingPathComponent(name))
        enqueue(WAPending(clientId: clientId, conversationId: conversationId, type: attachment.kind, text: caption,
                          replyToId: replyTo?.id, replyToWamid: replyTo?.wamid, file: name, fileName: attachment.fileName,
                          mimeType: attachment.mimeType, durationMs: attachment.durationMs, seenId: seenId, createdAt: Date()))
    }

    func resend(_ clientId: String) {
        guard let pending = outbox.first(where: { $0.clientId == clientId }) else { return }
        // Held back before: ask again instead of sending.
        if pending.state == WAPending.heldBack {
            setPending(clientId) { $0.isDeclined = false }
            return save()
        }
        deliverInOrder(pending)
    }

    /// "Send anyway": the person has seen the colleague's reply. Same client ids as before.
    func sendAnyway(_ held: [WAPending]) {
        for item in held {
            setPending(item.clientId) {
                $0.seenId = item.newerReply?.id
                $0.newerReply = nil
                $0.state = .sending
            }
            deliverInOrder(item)
        }
        save()
    }

    /// "Don't send": texts go back into the composer, files stay as unsent messages.
    func takeBack(_ held: [WAPending]) {
        for item in held {
            guard item.type == .text else {
                setPending(item.clientId) { $0.isDeclined = true }
                continue
            }
            let id = item.conversationId
            drafts[id] = [drafts[id], item.text].compactMap { $0 }.joined(separator: "\n")
            draftSeen[id] = item.newerReply?.id ?? draftSeen[id] ?? item.seenId
            remove(item.clientId)
        }
        save()
    }

    func discard(_ clientId: String) {
        guard !delivering.contains(clientId) else { return }
        remove(clientId)
    }

    private static func newId() -> String { UUID().uuidString.lowercased() }

    private func enqueue(_ pending: WAPending) {
        guard session != nil else { return }
        outbox.append(pending)
        save()
        deliverInOrder(pending)
    }

    /// Texts of a chat go out one after the other, files next to them.
    private func deliverInOrder(_ pending: WAPending) {
        guard pending.type == .text else {
            Task { await deliver(pending.clientId) }
            return
        }
        let before = textQueue[pending.conversationId]
        textQueue[pending.conversationId] = Task {
            await before?.value
            await deliver(pending.clientId)
        }
    }

    /// After a reconnect. Old ones wait for the user: "on my way" an hour late is wrong.
    private func repeatUnsent() {
        for pending in outbox where pending.state == .failed(nil) && pending.createdAt.timeIntervalSinceNow > -15 * 60 {
            deliverInOrder(pending)
        }
    }

    private func deliver(_ clientId: String) async {
        guard let s = session, let pending = outbox.first(where: { $0.clientId == clientId }),
              delivering.insert(clientId).inserted else { return }
        setPending(clientId) { $0.state = .sending }
        let background = UIApplication.shared.beginBackgroundTask(withName: "whatsapp-send")
        defer { UIApplication.shared.endBackgroundTask(background) }

        do {
            let message = try await send(pending, s)
            guard s === session else { return }
            messageChanges.send(.upsert(message))
            settle([message])
        } catch {
            guard s === session else { return }
            let failure = Self.readable(error)
            setPending(clientId) {
                $0.state = .failed(failure.code)
                $0.isDeclined = false
                $0.newerReply = failure.reply.map {
                    .init(id: $0.id, sentBy: $0.sentBy, text: $0.body ?? $0.fileName, type: $0.type)
                }
            }
            if let reply = failure.reply {
                messageChanges.send(.upsert(reply))
                await loadNames([reply])
            }
        }
        delivering.remove(clientId)
        save()
    }

    private func send(_ pending: WAPending, _ s: Session) async throws -> WAMessage {
        struct Text: Encodable {
            let action = "text", conversation_id: String, client_id: String, text: String, reply_to_message_id: String?
            let seen_message_id: String?
        }
        struct Media: Encodable {
            let action = "media", conversation_id: String, client_id: String, type: String, path: String
            let mime_type: String, file_name: String, text: String?, reply_to_message_id: String?, seen_message_id: String?
        }
        guard let file = pending.fileURL else {
            return try await callSendForMessage(Text(conversation_id: pending.conversationId, client_id: pending.clientId,
                                                     text: pending.text, reply_to_message_id: pending.replyToId,
                                                     seen_message_id: pending.seenId))
        }
        let path = WhatsApp.uploadPath(companyId: s.companyId, clientId: pending.clientId, fileName: file.lastPathComponent)
        let mime = pending.mimeType ?? "application/octet-stream"
        if !pending.uploaded {
            guard FileManager.default.fileExists(atPath: file.path) else { throw WAError(code: "file_not_found") }
            do {
                try await s.client.storage.from(Self.bucket).upload(path, fileURL: file, options: FileOptions(contentType: mime))
            } catch let error as StorageError where error.statusCode == "409" || error.error == "Duplicate" {
                // An earlier try got through, only its answer was lost.
            } catch let error as StorageError where error.statusCode == "413" {
                throw WAError(code: "file_too_large")
            }
            guard s === session else { throw CancellationError() }
            setPending(pending.clientId) { $0.uploaded = true }
            save()
        }
        return try await callSendForMessage(Media(
            conversation_id: pending.conversationId, client_id: pending.clientId, type: pending.type.rawValue, path: path,
            mime_type: mime, file_name: pending.fileName ?? file.lastPathComponent,
            text: pending.text.isEmpty ? nil : pending.text, reply_to_message_id: pending.replyToId, seen_message_id: pending.seenId
        ))
    }

    private func setPending(_ clientId: String, _ change: (inout WAPending) -> Void) {
        guard let index = outbox.firstIndex(where: { $0.clientId == clientId }) else { return }
        change(&outbox[index])
    }

    /// The server has these: drop our local copies, keep their files as cache.
    /// Call it after showing them, otherwise the message blinks.
    func settle(_ messages: [WAMessage]) {
        for message in messages {
            guard let clientId = message.clientId, let pending = outbox.first(where: { $0.clientId == clientId }) else { continue }
            if let file = pending.fileURL, let path = message.mediaPath {
                try? FileManager.default.moveItem(at: file, to: WhatsAppFiles.cached(path))
            }
            remove(clientId)
        }
    }

    private func remove(_ clientId: String) {
        guard let pending = outbox.first(where: { $0.clientId == clientId }) else { return }
        if let file = pending.fileURL { try? FileManager.default.removeItem(at: file) }
        outbox.removeAll { $0.clientId == clientId }
        save()
    }

    // MARK: - Edge function

    private struct Answer: Decodable { let message: WAMessage }

    private func callSendForMessage(_ body: some Encodable & Sendable) async throws -> WAMessage {
        try JSONDecoder().decode(Answer.self, from: try await callSend(body)).message
    }

    @discardableResult
    private func callSend(_ body: some Encodable & Sendable) async throws -> Data {
        guard let s = session else { throw CancellationError() }
        let client = s.client
        do {
            // The SDK waits 150 s; repeating is safe, so give up earlier.
            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    try await client.functions.invoke("whatsapp-send", options: .init(body: body)) { data, _ in data }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(60))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                return try await group.next() ?? Data()
            }
        } catch {
            throw Self.readable(error)
        }
    }

    /// Never passes on the original error: it can contain signed addresses.
    private static func readable(_ error: Error) -> WAError {
        if let error = error as? WAError { return error }
        if let error = error as? PostgrestError { return WAError(code: error.message) }
        if case FunctionsError.httpError(let status, let data)? = error as? FunctionsError, (400..<500).contains(status) || status == 502 {
            struct Body: Decodable { let error: String, message: WAMessage? }
            let body = try? JSONDecoder().decode(Body.self, from: data)
            // A lapsed login is repeated like a lost connection.
            return WAError(code: status == 401 || status == 429 ? nil : body?.error, reply: body?.message)
        }
        return WAError(code: nil)
    }

    // MARK: - Files

    /// Keeps nothing in the HTTP cache: the addresses are signed.
    private static let downloadSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestFixtures") {
            configuration.protocolClasses = [FixtureURLProtocol.self]
        }
        #endif
        return URLSession(configuration: configuration)
    }()

    /// Local copy of a media file, downloaded on first use.
    func mediaFile(_ path: String) async throws -> URL {
        let target = WhatsAppFiles.cached(path)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        if let running = downloads[path] { return try await running.value }
        guard let s = session else { throw CancellationError() }

        let task = Task<URL, Error> {
            do {
                let signed = try await s.client.storage.from(Self.bucket).createSignedURL(path: path, expiresIn: 3600)
                let (file, response) = try await Self.downloadSession.download(from: signed)
                guard (response as? HTTPURLResponse)?.statusCode == 200, s === self.session else {
                    try? FileManager.default.removeItem(at: file)
                    throw WAError(code: nil)
                }
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: file, to: target)
                return target
            } catch {
                throw Self.readable(error)
            }
        }
        downloads[path] = task
        defer { if s === session { downloads[path] = nil } }
        return try await task.value
    }
}
