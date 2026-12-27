import Combine
import Foundation
import Supabase

/// One open WhatsApp chat: loaded pages, realtime changes and what is still
/// waiting to be sent, merged into one list.
@MainActor
final class ChatViewModel: ObservableObject {
    let conversationId: String

    @Published private(set) var messages: [WAMessage] = []
    @Published private(set) var isLoading = true
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var hasOlder = false
    @Published private(set) var loadFailed = false
    @Published var replyTo: WAMessage?
    @Published var error: String?
    /// Newest server message that has been on screen; nil = nothing yet.
    @Published private(set) var seenId: String?
    var isAtBottom = true { didSet { noteSeen() } }

    private let service = WhatsAppService.shared
    private var loaded: [WAMessage] = []
    private var observers: Set<AnyCancellable> = []
    /// Changed by realtime while a request was running: the answer is older.
    private var changedMeanwhile: Set<String> = []
    private var isVisible = false
    private var lastReadId: String?

    init(conversationId: String) {
        self.conversationId = conversationId
        service.messageChanges.sink { [weak self] in self?.handle($0) }.store(in: &observers)
        service.$outbox.map { $0.filter { $0.conversationId == conversationId } }.removeDuplicates()
            .sink { [weak self] in self?.rebuild($0) }
            .store(in: &observers)
    }

    var conversation: WAConversation? { service.conversation(conversationId) }

    func pending(_ message: WAMessage) -> WAPending? {
        message.id.hasPrefix("local-") ? service.outbox.first { $0.clientId == message.clientId } : nil
    }

    func quoted(_ wamid: String) -> WAMessage? { loaded.first { $0.wamid == wamid } }

    // MARK: - Loading

    func load() async {
        await service.ensureLoaded(conversationId)
        let limit = min(200, max(WhatsAppService.pageSize, loaded.count))
        changedMeanwhile = []
        do {
            let page = try await service.messages(conversationId, offset: 0, limit: limit)
            let known = Set(loaded.map(\.id))
            // No overlap: more was missed than one page, so start over instead of leaving a hole.
            if page.count == limit, !page.contains(where: { known.contains($0.id) }) { loaded = [] }
            if loaded.isEmpty { hasOlder = page.count == limit }
            merge(page)
            loadFailed = false
            await markRead()
        } catch is CancellationError {
            // No session yet: `start` asks again.
            return
        } catch {
            loadFailed = loaded.isEmpty
        }
        isLoading = false
    }

    func loadOlder() async {
        guard hasOlder, !isLoadingOlder, !isLoading else { return }
        isLoadingOlder = true
        changedMeanwhile = []
        if let page = try? await service.messages(conversationId, offset: loaded.count) {
            hasOlder = page.count == WhatsAppService.pageSize
            merge(page)
        }
        isLoadingOlder = false
    }

    private func merge(_ page: [WAMessage]) {
        loaded = WhatsApp.mergeMessages(loaded, page.filter { !changedMeanwhile.contains($0.id) })
        rebuild(service.outbox.filter { $0.conversationId == conversationId })
        service.settle(page)
        Task { await service.loadNames(page) }
    }

    /// The server's rows win over the local ones with the same client id.
    private func rebuild(_ outbox: [WAPending]) {
        messages = WhatsApp.mergeMessages(outbox.map(\.message), loaded)
        noteSeen()
    }

    private func noteSeen() {
        guard isVisible, isAtBottom, let id = WhatsApp.newestId(loaded), id != seenId else { return }
        seenId = id
        service.noteSeen(id, in: conversationId)
        let conversationId = conversationId
        Task { await service.memberSeen(id, in: conversationId) }
    }

    private func handle(_ change: WhatsAppService.MessageChange) {
        switch change {
        case .upsert(let message):
            guard message.conversationId == conversationId else {
                // Two chats of one customer were merged.
                if loaded.contains(where: { $0.id == message.id }) { handle(.delete(message.id)) }
                return
            }
            if let current = loaded.first(where: { $0.id == message.id }), WhatsApp.isOutdated(message, than: current) { return }
            changedMeanwhile.insert(message.id)
            loaded = WhatsApp.mergeMessages(loaded, [message])
            rebuild(service.outbox.filter { $0.conversationId == conversationId })
            if message.direction == .inbound { Task { await markRead() } } else { Task { await service.loadNames([message]) } }
        case .delete(let id):
            changedMeanwhile.insert(id)
            guard loaded.contains(where: { $0.id == id }) else { return }
            loaded.removeAll { $0.id == id }
            rebuild(service.outbox.filter { $0.conversationId == conversationId })
        case .reload:
            Task { await load() }
        }
    }

    // MARK: - Read

    /// Visible = on screen while the app is in the foreground.
    func setVisible(_ visible: Bool) {
        isVisible = visible
        service.setVisible(conversationId, visible, screen: ObjectIdentifier(self))
        noteSeen()
        if visible { Task { await markRead() } }
    }

    private func markRead() async {
        guard isVisible, let id = WhatsApp.lastInboundId(loaded),
              id != lastReadId || (conversation?.unreadCount ?? 0) > 0 else { return }
        let before = lastReadId
        lastReadId = id
        do { try await service.markRead(conversationId, upTo: id) } catch { lastReadId = before }
    }

    // MARK: - Actions

    func sendText(_ text: String) {
        service.sendText(text, in: conversationId, replyTo: replyTo, seenId: service.draftSeen[conversationId] ?? seenId)
        replyTo = nil
    }

    /// `seenId`: what was on screen when choosing or recording began.
    func send(_ attachments: [PreparedAttachment], caption: String, seenId: String?) {
        for (index, attachment) in attachments.enumerated() {
            do {
                try service.sendMedia(attachment, caption: index == 0 ? caption : "", in: conversationId,
                                      replyTo: index == 0 ? replyTo : nil, seenId: seenId)
            } catch {
                self.error = AttachmentError.unreadable.errorDescription
            }
        }
        replyTo = nil
    }

    /// Unsent messages a colleague's reply holds back, one decision for all.
    var heldBack: [WAPending] {
        let held = service.outbox.filter { $0.conversationId == conversationId && $0.needsDecision }
        return held.filter { $0.newerReply?.id == held.first?.newerReply?.id }
    }

    func takeBack(_ held: [WAPending]) {
        if replyTo == nil, let quoted = held.first(where: { $0.type == .text })?.replyToId {
            replyTo = loaded.first { $0.id == quoted }
        }
        service.takeBack(held)
    }

    /// Asked about before sending again; the server refuses what we have not loaded yet.
    func colleagueReplied(after message: WAMessage) -> Bool {
        pending(message) == nil && WhatsApp.colleagueReplied(after: message, in: loaded, me: service.userId)
    }

    func retry(_ message: WAMessage) {
        if let clientId = pending(message)?.clientId { return service.resend(clientId) }
        let seenId = WhatsApp.newestId(loaded) ?? message.id
        perform {
            do { try await self.service.retry(message, seenId: seenId) } catch {
                await self.load() // shows the reply the server refused for
                throw error
            }
        }
    }

    func reloadMedia(_ message: WAMessage) {
        perform { try await self.service.reloadMedia(message) }
    }

    /// The same emoji again removes it.
    func react(_ message: WAMessage, _ emoji: String) {
        let next = message.reactionOut == emoji ? "" : emoji
        setReaction(message.id, next.isEmpty ? nil : next)
        perform {
            do { try await self.service.react(message, next) } catch {
                self.setReaction(message.id, message.reactionOut)
                throw error
            }
        }
    }

    private func setReaction(_ id: String, _ emoji: String?) {
        guard var message = loaded.first(where: { $0.id == id }) else { return }
        message.reactionOut = emoji
        merge([message])
    }

    func update(_ patch: [String: AnyJSON]) {
        perform { try await self.service.update(self.conversationId, patch) }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    /// Local file of a message, whether sent from here or downloaded.
    func file(_ message: WAMessage) async throws -> URL {
        if let local = pending(message)?.fileURL { return local }
        guard let path = WhatsApp.playablePath(message) else { throw WAError(code: "file_not_found") }
        return try await service.mediaFile(path)
    }
}
