import SwiftUI

struct ChatRef: Hashable, Identifiable { let id: String }

/// The one inbox list (chats and reports), with the open chat next to it where
/// there is room (iPad).
struct WhatsAppInboxView: View {
    @Binding var openChat: ChatRef?
    @ObservedObject var tickets: InboxViewModel
    @Binding var kind: InboxKind
    /// nil = not measured yet; a chat pushed too early would hide the list on an iPad.
    @State private var isWide: Bool?

    var body: some View {
        HStack(spacing: 0) {
            ConversationListView(selectedId: isWide == true ? openChat?.id : nil, tickets: tickets, kind: $kind) { openChat = ChatRef(id: $0) }
                .frame(maxWidth: isWide == true ? 340 : .infinity)
            if isWide == true {
                Divider()
                if let openChat {
                    ChatView(conversationId: openChat.id, isInline: true)
                        .id(openChat.id)
                        .frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView("Select a chat", systemImage: "message")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background { widthReader(initial: true) }
        .navigationTitle("Inbox")
        .navigationDestination(item: Binding(
            get: { isWide == false ? openChat : nil },
            set: { if isWide == false { openChat = $0 } }
        )) { ref in
            // Measured here too: the covered list is not laid out when the iPad is turned.
            // Not initially, that would still be the size from before turning.
            ChatView(conversationId: ref.id).id(ref.id).background { widthReader(initial: false) }
        }
    }

    private func widthReader(initial: Bool) -> some View {
        GeometryReader { geometry in
            Color.clear.onChange(of: geometry.size.width, initial: initial) { _, width in
                if width > 0, isWide != (width >= 700) { isWide = width >= 700 }
            }
        }
    }
}

// MARK: - List

private struct ConversationListView: View {
    let selectedId: String?
    @ObservedObject var tickets: InboxViewModel
    @Binding var kind: InboxKind
    let onSelect: (String) -> Void

    @ObservedObject private var service = WhatsAppService.shared
    @SceneStorage("whatsapp-filter") private var filter: WhatsApp.Filter = .open
    @State private var query = ""
    @State private var isOnScreen = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let rows = InboxEntry.list(
            chats: service.conversations, tickets: tickets.items, status: filter, kind: kind, query: query
        )
        List {
            Section {
                ForEach(rows) { entry in
                    switch entry {
                    case .ticket(let item):
                        TicketRow(item: item, viewModel: tickets)
                    case .chat(let conversation):
                        chatRow(conversation)
                    }
                }
            } header: {
                if query.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        filterPills
                        kindPills
                    }
                    .padding(.bottom, 4)
                }
            }
            .textCase(nil)
        }
        .listStyle(.plain)
        .onAppear { isOnScreen = true; service.setListVisible(scenePhase == .active) }
        .onDisappear { isOnScreen = false; service.setListVisible(false) }
        .onChange(of: scenePhase) { _, phase in service.setListVisible(isOnScreen && phase == .active) }
        .overlay { if rows.isEmpty { emptyState } }
        .searchable(text: $query, prompt: "Search inbox")
        .dataRefreshable {
            async let chats: Void = service.refresh()
            async let reports: Void = tickets.load()
            _ = await (chats, reports)
        }
        .accessibilityIdentifier("whatsapp-conversations")
    }

    private func chatRow(_ conversation: WAConversation) -> some View {
        Button { onSelect(conversation.id) } label: {
            ConversationRow(
                conversation: conversation,
                machineName: service.machineName(conversation.machineId),
                draft: service.drafts[conversation.id],
                hasUnsent: service.outbox.contains { $0.conversationId == conversation.id && $0.state != .sending }
            )
        }
        .buttonStyle(.plain)
        .listRowBackground(conversation.id == selectedId ? Color.accentColor.opacity(0.14) : nil)
        .swipeActions(edge: .leading) {
            if let marked = markAction(conversation) {
                Button { setMarked(conversation, marked) } label: {
                    marked
                        ? Label("Mark as unread", systemImage: "envelope.badge")
                        : Label("Mark as read", systemImage: "envelope.open")
                }
                .tint(.blue)
            }
        }
        .swipeActions(edge: .trailing) {
            Button { toggleDone(conversation) } label: {
                conversation.status == .done
                    ? Label("Reopen", systemImage: "arrow.uturn.left")
                    : Label("Done", systemImage: "checkmark.circle")
            }
            .tint(conversation.status == .done ? .blue : .green)
        }
        .contextMenu {
            if let marked = markAction(conversation) {
                Button { setMarked(conversation, marked) } label: {
                    marked
                        ? Label("Mark as unread", systemImage: "envelope.badge")
                        : Label("Mark as read", systemImage: "envelope.open")
                }
            }
            Button { toggleDone(conversation) } label: {
                conversation.status == .done
                    ? Label("Reopen", systemImage: "arrow.uturn.left")
                    : Label("Mark as done", systemImage: "checkmark.circle")
            }
        }
    }

    /// Chips for the kinds that occur; WhatsApp only where the company uses it.
    private var kinds: [InboxKind] {
        InboxKind.allCases.filter { k in
            switch k {
            case .all: true
            case .whatsapp: service.isAvailable || !service.conversations.isEmpty
            default: tickets.items.contains { $0.kind == k.ticketKind }
            }
        }
    }

    private func kindCount(_ k: InboxKind) -> Int {
        let chats = WhatsApp.unreadChats(service.conversations)
        let open = tickets.items.filter(\.isOpen)
        switch k {
        case .all: return chats + open.count
        case .whatsapp: return chats
        default: return open.filter { $0.kind == k.ticketKind }.count
        }
    }

    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(WhatsApp.Filter.allCases) { item in
                    InboxPill(
                        label: item.label,
                        count: item == .unread ? WhatsApp.unreadChats(service.conversations) : 0,
                        isSelected: filter == item, color: .blue
                    ) { filter = item }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var kindPills: some View {
        if kinds.count > 2 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(kinds) { k in
                        InboxPill(label: k.label, count: kindCount(k), isSelected: kind == k, color: .indigo) { kind = k }
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if service.isLoading {
            ProgressView()
        } else if tickets.isLoading, tickets.items.isEmpty, service.conversations.isEmpty {
            ProgressView()
        } else if service.loadFailed, service.conversations.isEmpty, tickets.items.isEmpty {
            ContentUnavailableView {
                Label("Chats could not be loaded", systemImage: "wifi.exclamationmark")
            } actions: {
                Button("Try again") { Task { await service.refresh() } }.buttonStyle(.bordered)
            }
        } else if !query.isEmpty {
            ContentUnavailableView.search
        } else {
            let empty = service.conversations.isEmpty && tickets.items.isEmpty
            ContentUnavailableView(
                empty ? "Inbox is empty" : "Nothing here",
                systemImage: "tray",
                description: empty ? Text("Chats and reports from the machine pages appear here.") : nil
            )
        }
    }

    /// true = can be put back on unread, false = the mark can be taken off, nil = neither
    /// (unread messages are only read by opening the chat).
    private func markAction(_ conversation: WAConversation) -> Bool? {
        if !conversation.isUnread { return true }
        return conversation.markedUnread && conversation.unreadCount == 0 ? false : nil
    }

    private func setMarked(_ conversation: WAConversation, _ marked: Bool) {
        Task { try? await service.update(conversation.id, ["marked_unread": .bool(marked)]) }
    }

    private func toggleDone(_ conversation: WAConversation) {
        let status: WAConversation.Status = conversation.status == .done ? .open : .done
        Task { try? await service.update(conversation.id, ["status": .string(status.rawValue)]) }
    }
}

private extension WhatsApp.Filter {
    var label: LocalizedStringKey {
        switch self {
        case .open: "Open"
        case .unread: "Unread"
        case .done: "chat_filter_done"
        case .all: "All"
        }
    }
}

// MARK: - Row

private struct ConversationRow: View {
    let conversation: WAConversation
    let machineName: String?
    let draft: String?
    let hasUnsent: Bool

    private var name: String { WhatsApp.conversationName(conversation) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ChatAvatar(name: name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: name)
                        .font(.subheadline.weight(conversation.isUnread ? .bold : .medium))
                        .lineLimit(1)
                    if conversation.status == .done {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .accessibilityLabel(Text("Done"))
                    }
                    Spacer(minLength: 8)
                    if let date = conversation.lastMessageAt {
                        Text(verbatim: ChatDates.short(date))
                            .font(.caption)
                            .foregroundStyle(conversation.isUnread ? Color.accentColor : .secondary)
                    }
                }
                HStack(alignment: .top) {
                    preview
                        .font(.subheadline)
                        .foregroundStyle(conversation.isUnread ? .primary : .secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if conversation.unreadCount > 0 {
                        Text(verbatim: "\(conversation.unreadCount)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .frame(minWidth: 20)
                            .background(Color.accentColor, in: Capsule())
                            .accessibilityLabel(Text("\(conversation.unreadCount) unread"))
                    } else if conversation.markedUnread {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 10, height: 10)
                            .padding(.top, 4)
                            .accessibilityLabel(Text("Marked as unread"))
                    }
                }
                if hasUnsent {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.circle.fill")
                        Text("Not sent")
                    }
                    .font(.caption)
                    .foregroundStyle(.red)
                }
                PresenceHint(conversationId: conversation.id, isShort: true)
                if let machineName {
                    HStack(spacing: 4) {
                        Image(systemName: "storefront")
                        Text(verbatim: machineName).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var preview: Text {
        if let draft {
            return Text("Draft:").foregroundColor(.orange) + Text(verbatim: " \(draft)")
        }
        var text = Text(verbatim: "")
        if conversation.lastMessageDirection == .outbound {
            text = Text(Image(systemName: "arrowshape.turn.up.left")).font(.caption) + Text(verbatim: " ")
        }
        let body = conversation.lastMessagePreview ?? ""
        guard let type = conversation.lastMessageType, type != .text else { return text + Text(verbatim: body) }
        text = text + Text(Image(systemName: type.icon)).font(.caption) + Text(verbatim: " ")
        return text + (body.isEmpty ? Text(type.label) : Text(verbatim: body))
    }
}

struct ChatAvatar: View {
    let name: String
    var size: CGFloat = 40

    /// Same customer, same colour, so people are told apart at a glance.
    private var tint: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .brown, .cyan]
        let hash = name.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value }
        return palette[Int(hash % UInt32(palette.count))]
    }

    var body: some View {
        let words = name.split(separator: " ").filter { $0.contains(where: \.isLetter) }
        let initials = [words.first, words.count > 1 ? words.last : nil].compactMap { $0?.first(where: \.isLetter) }
        ZStack {
            Circle().fill(tint.opacity(0.18))
            if initials.isEmpty {
                Image(systemName: "person.fill")
            } else {
                Text(verbatim: String(initials).uppercased())
            }
        }
        .font(.system(size: size * 0.38, weight: .semibold))
        .foregroundStyle(tint)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension WAMessageType {
    var label: LocalizedStringKey {
        switch self {
        case .text: "Message"
        case .image: "Photo"
        case .video: "Video"
        case .audio: "Audio"
        case .voice: "Voice message"
        case .document: "Document"
        case .sticker: "Sticker"
        case .location: "Location"
        case .contacts: "Contact"
        case .unsupported: "New message"
        }
    }

    var icon: String {
        switch self {
        case .text, .unsupported: "text.bubble"
        case .image: "camera.fill"
        case .video: "video.fill"
        case .audio: "music.note"
        case .voice: "mic.fill"
        case .document: "doc.fill"
        case .sticker: "face.smiling"
        case .location: "mappin.and.ellipse"
        case .contacts: "person.fill"
        }
    }
}

enum ChatDates {
    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    /// "Today", "Yesterday", then the date.
    static func day(_ date: Date) -> String { day.string(from: date) }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func short(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return time(date) }
        if Calendar.current.isDateInYesterday(date) { return day(date) }
        return date.formatted(date: .numeric, time: .omitted)
    }
}
