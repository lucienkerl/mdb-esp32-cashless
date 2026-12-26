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
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search name, number or text")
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

    /// Open, unread, done, all: chips with counts, as on the web and Android.
    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(WhatsApp.Filter.allCases) { item in
                    let count = statusCount(item)
                    let selected = filter == item
                    Button { filter = item } label: {
                        HStack(spacing: 4) {
                            Text(item.label)
                            if count > 0 { Text(verbatim: "\(count)").monospacedDigit().opacity(0.8) }
                        }
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(selected ? Color(uiColor: .label) : Color(uiColor: .secondarySystemFill), in: Capsule())
                        .foregroundStyle(selected ? Color(uiColor: .systemBackground) : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityIdentifier("inbox-status")
    }

    private func statusCount(_ item: WhatsApp.Filter) -> Int {
        guard item == .open || item == .unread else { return 0 }
        return InboxEntry.list(chats: service.conversations, tickets: tickets.items, status: item, kind: kind, query: "").count
    }

    @ViewBuilder
    private var kindPills: some View {
        if kinds.count > 2 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(kinds) { k in
                        InboxPill(label: k.label, count: kindCount(k), isSelected: kind == k, color: ChatColors.send) { kind = k }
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

    /// Three lines at most: who and when, what was written, what it is about.
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ChatAvatar(name: name, key: conversation.id)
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
                            .foregroundStyle(conversation.isUnread ? ChatColors.unread : .secondary)
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    preview
                        .font(.subheadline)
                        .foregroundStyle(conversation.isUnread ? .primary : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if conversation.unreadCount > 0 {
                        Text(verbatim: "\(conversation.unreadCount)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .frame(minWidth: 20)
                            .background(ChatColors.unread, in: Capsule())
                            .accessibilityLabel(Text("\(conversation.unreadCount) unread"))
                    } else if conversation.markedUnread {
                        Circle()
                            .fill(ChatColors.unread)
                            .frame(width: 10, height: 10)
                            .accessibilityLabel(Text("Marked as unread"))
                    }
                }
                details
            }
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Third line: the machine, then whatever matters most right now.
    @ViewBuilder
    private var details: some View {
        let isClosed = WhatsApp.windowLeft(conversation.lastInboundAt) <= 0
        if machineName != nil || hasUnsent || isClosed || conversation.status == .open {
            HStack(spacing: 6) {
                if let machineName {
                    HStack(spacing: 3) {
                        Image(systemName: "storefront")
                        Text(verbatim: machineName).lineLimit(1)
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                    .layoutPriority(-1)
                }
                if hasUnsent {
                    Label("Not sent", systemImage: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    PresenceHint(conversationId: conversation.id, isShort: true)
                    if isClosed, conversation.lastInboundAt != nil {
                        Label("Window closed", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .labelStyle(TightLabel())
            .lineLimit(1)
        }
    }

    private var preview: Text {
        if let draft {
            return Text("Draft:").foregroundColor(.orange) + Text(verbatim: " \(draft)")
        }
        // As on the web: "We: …" for our own last message, the kind only when there is no text.
        let body = conversation.lastMessagePreview ?? ""
        let content: Text = if let type = conversation.lastMessageType, type != .text, body.isEmpty {
            Text(type.label)
        } else {
            Text(verbatim: body)
        }
        guard conversation.lastMessageDirection == .outbound else { return content }
        return Text("We:") + Text(verbatim: " ") + content
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

struct ChatAvatar: View {
    let name: String
    /// What the colour follows: the conversation id, as on the web.
    var key: String? = nil
    var size: CGFloat = 40
    @Environment(\.colorScheme) private var scheme

    /// The web's palette (Tailwind 100/800 light, 900/100 dark): same customer, same colour everywhere.
    private static let palette: [(UInt32, UInt32, UInt32, UInt32)] = [
        (0xDBEAFE, 0x1E40AF, 0x1E3A8A, 0xDBEAFE), (0xEDE9FE, 0x5B21B6, 0x4C1D95, 0xEDE9FE),
        (0xFCE7F3, 0x9D174D, 0x831843, 0xFCE7F3), (0xFEF3C7, 0x78350F, 0x78350F, 0xFEF3C7),
        (0xCCFBF1, 0x115E59, 0x134E4A, 0xCCFBF1), (0xFFEDD5, 0x7C2D12, 0x7C2D12, 0xFFEDD5),
        (0xE0F2FE, 0x0C4A6E, 0x0C4A6E, 0xE0F2FE), (0xECFCCB, 0x365314, 0x365314, 0xECFCCB),
    ]

    private var colors: (background: Color, text: Color) {
        let hash = (key ?? name).utf16.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) }
        let c = Self.palette[Int(hash % UInt32(Self.palette.count))]
        return scheme == .dark ? (Color(hex: c.2).opacity(0.6), Color(hex: c.3)) : (Color(hex: c.0), Color(hex: c.1))
    }

    /// "Anna Weber" → "AW", "+49 170…" → "+49", "@erika" → "E", as on the web.
    private var initials: String {
        if name.hasPrefix("+") { return String(name.prefix(3)) }
        let words = name.replacingOccurrences(of: "@", with: "").split(separator: " ").filter { $0.contains(where: \.isLetter) }
        guard let first = words.first?.first else { return String(name.prefix(1)).uppercased() }
        let last = words.count > 1 ? words.last?.first.map(String.init) ?? "" : ""
        return (String(first) + last).uppercased()
    }

    var body: some View {
        ZStack {
            Circle().fill(colors.background)
            Text(verbatim: initials)
        }
        .font(.system(size: size * (initials.count > 2 ? 0.32 : 0.38), weight: .semibold))
        .foregroundStyle(colors.text)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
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
        case .template: "Template"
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
        case .template: "text.badge.checkmark"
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
