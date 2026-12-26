import SwiftUI

/// Operator inbox screen — mirrors the web `/inbox` page: WhatsApp chats and the
/// reports from the machine pages in one list, filtered by status and kind.
struct InboxView: View {
    /// Where a notification or the dashboard wants the inbox to start:
    /// `.whatsapp` = chats only, `.tickets` = everything (reports included).
    enum Segment: String { case whatsapp, tickets }

    @ObservedObject private var whatsApp = WhatsAppService.shared
    /// Also set by a tap on a report's notification (`NotificationService`).
    static let segmentKey = "inbox-segment"
    @AppStorage(InboxView.segmentKey) private var segment: String = ""
    @StateObject private var tickets = InboxViewModel()
    @State private var openChat: ChatRef?
    @State private var kind: InboxKind = .all

    var body: some View {
        WhatsAppInboxView(openChat: $openChat, tickets: tickets, kind: $kind)
            .navigationBarTitleDisplayMode(.inline)
            .task { await tickets.load() }
            .onChange(of: segment, initial: true) { _, value in
                guard let start = Segment(rawValue: value) else { return }
                kind = start == .whatsapp ? .whatsapp : .all
                segment = ""
            }
            .onChange(of: whatsApp.requestedConversationId, initial: true) { _, id in
                guard let id else { return }
                openChat = ChatRef(id: id)
                whatsApp.requestedConversationId = nil
            }
            .alert("Error", isPresented: .init(
                get: { tickets.error != nil },
                set: { if !$0 { tickets.error = nil } }
            )) {
                Button("OK") { tickets.error = nil }
            } message: {
                Text(tickets.error ?? "")
            }
    }
}

/// The kind chips of the one inbox: chats and the three kinds of reports.
enum InboxKind: String, CaseIterable, Identifiable {
    case all, whatsapp, problem, feedback, wish
    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .whatsapp: "WhatsApp"
        case .problem: "inbox_kind_problem"
        case .feedback: "inbox_kind_feedback"
        case .wish: "inbox_kind_wish"
        }
    }

    var ticketKind: InboxItem.Kind? {
        switch self {
        case .problem: .problem
        case .feedback: .feedback
        case .wish: .wish
        default: nil
        }
    }
}

/// One row of the inbox: a chat or a report, newest first.
enum InboxEntry: Identifiable {
    case chat(WAConversation)
    case ticket(InboxItem)

    var id: String {
        switch self {
        case .chat(let c): "c-\(c.id)"
        case .ticket(let t): "\(t.source.rawValue)-\(t.id.uuidString)"
        }
    }

    var date: Date {
        switch self {
        case .chat(let c): c.lastMessageAt ?? .distantPast
        case .ticket(let t): t.createdAt
        }
    }

    /// Same rules as the web's `inboxEntries` (`app/lib/inbox.ts`).
    static func list(
        chats: [WAConversation], tickets: [InboxItem], status: WhatsApp.Filter, kind: InboxKind, query: String
    ) -> [InboxEntry] {
        var out: [InboxEntry] = []
        if kind == .all || kind == .whatsapp {
            out += WhatsApp.filterConversations(chats, query.isEmpty ? status : .all, query: query).map(InboxEntry.chat)
        }
        if kind != .whatsapp, status != .unread || !query.isEmpty {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            out += tickets.filter { t in
                if let k = kind.ticketKind, t.kind != k { return false }
                if !q.isEmpty {
                    return [t.message, t.machineName ?? "", t.email ?? ""].contains { $0.lowercased().contains(q) }
                }
                switch status {
                case .open: return t.isOpen
                case .done: return !t.isOpen
                case .unread: return false
                case .all: return true
                }
            }.map(InboxEntry.ticket)
        }
        return out.sorted { $0.date > $1.date }
    }
}

// MARK: - Filter pills

    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                InboxPill(
                    label: "All",
                    count: viewModel.items.count,
                    isSelected: viewModel.kindFilter == nil,
                    color: .blue
                ) {
                    viewModel.kindFilter = nil
                }

                InboxPill(
                    label: "Problem",
                    count: viewModel.openCount.problem,
                    isSelected: viewModel.kindFilter == .problem,
                    color: .red
                ) {
                    viewModel.kindFilter = .problem
                }

                InboxPill(
                    label: "Feedback",
                    count: viewModel.openCount.feedback,
                    isSelected: viewModel.kindFilter == .feedback,
                    color: .blue
                ) {
                    viewModel.kindFilter = .feedback
                }

                InboxPill(
                    label: "Wish",
                    count: viewModel.openCount.wish,
                    isSelected: viewModel.kindFilter == .wish,
                    color: .orange
                ) {
                    viewModel.kindFilter = .wish
                }
            }
            .padding(.vertical, 4)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(viewModel.showOnlyOpen
                 ? String(localized: "No open items", comment: "Empty state title on the Inbox screen when filtered to open items only")
                 : String(localized: "Inbox is empty", comment: "Empty state title on the Inbox screen when showing all items (not filtered to open only)"))
                .font(.title3.weight(.semibold))
            Text("When customers report a problem, leave feedback or submit a product wish from a machine page, it will appear here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Filter pill

struct InboxPill: View {
    let label: LocalizedStringKey
    let count: Int
    let isSelected: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.callout.weight(.medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(isSelected ? .white.opacity(0.25) : color.opacity(0.2))
                        .foregroundStyle(isSelected ? .white : color)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isSelected ? AnyShapeStyle(color) : AnyShapeStyle(Color(uiColor: .secondarySystemBackground)))
            .foregroundStyle(isSelected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Report row

/// A report from the machine page in the inbox list. Tap opens it in full.
struct TicketRow: View {
    let item: InboxItem
    @ObservedObject var viewModel: InboxViewModel
    @State private var showDetail = false
    @State private var confirmDelete = false

    var body: some View {
        Button { showDetail = true } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().fill(item.kind.color.opacity(0.18))
                    Image(systemName: item.kind.icon).foregroundStyle(item.kind.color)
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        (Text(item.kind.label) + Text(verbatim: " · ") + Text(verbatim: item.machineName ?? String(localized: "Unknown machine")))
                            .font(.subheadline.weight(item.isOpen ? .bold : .medium))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: ChatDates.short(item.createdAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: item.message)
                        .font(.subheadline)
                        .foregroundStyle(item.isOpen ? .primary : .secondary)
                        .lineLimit(2)
                    Text("From the machine page")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(item.isOpen ? 1 : 0.6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
        .swipeActions(edge: .trailing, allowsFullSwipe: item.isOpen) {
            if item.isOpen {
                Button(role: .destructive) { Task { await viewModel.markDismissed(item) } } label: {
                    Label("Dismiss", systemImage: "xmark.circle")
                }
                Button { Task { await viewModel.markReviewed(item) } } label: {
                    Label("Done", systemImage: "checkmark.circle")
                }
                .tint(.green)
            } else {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button { Task { await viewModel.reopen(item) } } label: {
                    Label("Reopen", systemImage: "arrow.uturn.left")
                }
                .tint(.blue)
            }
        }
        .disabled(viewModel.updatingId == item.id)
        .confirmationDialog(
            Text("Delete Notification", comment: "Confirmation dialog title before deleting an inbox notification"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete", comment: "Confirm inbox item deletion button"), role: .destructive) {
                Task { await viewModel.delete(item) }
            }
            Button(String(localized: "Cancel", comment: "Cancel inbox item deletion button"), role: .cancel) {}
        }
        .sheet(isPresented: $showDetail) {
            TicketDetailSheet(item: viewModel.items.first { $0.id == item.id && $0.source == item.source } ?? item, viewModel: viewModel)
        }
    }
}

/// A report in full: message, reply address, done / dismiss / reopen / delete.
private struct TicketDetailSheet: View {
    let item: InboxItem
    @ObservedObject var viewModel: InboxViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: item.message)
                        .font(.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text(verbatim: item.createdAt.formatted(date: .abbreviated, time: .shortened))
                }
                Section {
                    LabeledContent("Machine", value: item.machineName ?? String(localized: "Unknown machine"))
                    if let email = item.email, let url = URL(string: "mailto:\(email)?subject=\(subject)") {
                        Link(destination: url) { Label(email, systemImage: "envelope") }
                    }
                }
                Section {
                    if item.isOpen {
                        Button { Task { await viewModel.markReviewed(item); dismiss() } } label: {
                            Label("Mark as done", systemImage: "checkmark.circle")
                        }
                        Button { Task { await viewModel.markDismissed(item); dismiss() } } label: {
                            Label("Dismiss", systemImage: "xmark.circle")
                        }
                    } else {
                        Button { Task { await viewModel.reopen(item) } } label: {
                            Label("Reopen", systemImage: "arrow.uturn.left")
                        }
                    }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .disabled(viewModel.updatingId != nil)
            }
            .navigationTitle(Text(item.kind.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog(
                Text("Delete Notification", comment: "Confirmation dialog title before deleting an inbox notification"),
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Delete", comment: "Confirm inbox item deletion button"), role: .destructive) {
                    Task { await viewModel.delete(item); dismiss() }
                }
                Button(String(localized: "Cancel", comment: "Cancel inbox item deletion button"), role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var subject: String {
        let raw = "Re: " + item.kind.rawValue.capitalized
        return raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
    }
}

extension InboxItem.Kind {
    var label: LocalizedStringKey {
        switch self {
        case .problem: "inbox_kind_problem"
        case .feedback: "inbox_kind_feedback"
        case .wish: "inbox_kind_wish"
        }
    }

    var color: Color {
        switch self {
        case .problem: .red
        case .feedback: .blue
        case .wish: .orange
        }
    }

    var icon: String {
        switch self {
        case .problem: "exclamationmark.triangle.fill"
        case .feedback: "text.bubble.fill"
        case .wish: "lightbulb.fill"
        }
    }
}

#Preview {
    NavigationStack {
        InboxView()
    }
}
