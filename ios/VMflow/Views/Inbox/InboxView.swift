import SwiftUI

/// Operator inbox screen — mirrors the web `/inbox` page. Companies that use
/// WhatsApp switch between their chats and the messages from the machine pages;
/// everyone else only sees the latter.
struct InboxView: View {
    enum Segment: String { case whatsapp, tickets }

    @ObservedObject private var whatsApp = WhatsAppService.shared
    /// Also set by a tap on a report's notification (`NotificationService`).
    static let segmentKey = "inbox-segment"
    @AppStorage(InboxView.segmentKey) private var segment: Segment = .whatsapp
    @State private var openChat: ChatRef?

    var body: some View {
        if whatsApp.isAvailable || whatsApp.requestedConversationId != nil || openChat != nil {
            Group {
                if segment == .whatsapp {
                    WhatsAppInboxView(openChat: $openChat)
                } else {
                    TicketsView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Inbox", selection: $segment) {
                    Text(verbatim: "WhatsApp").tag(Segment.whatsapp)
                    Text("Reports", comment: "Inbox segment with problem reports, feedback and wishes from the machine pages").tag(Segment.tickets)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: whatsApp.requestedConversationId, initial: true) { _, id in
                guard let id else { return }
                segment = .whatsapp
                openChat = ChatRef(id: id)
                whatsApp.requestedConversationId = nil
            }
        } else {
            TicketsView()
        }
    }
}

/// Customer-submitted problem reports, feedback and product wishes,
/// with mark-reviewed / dismiss / delete actions.
private struct TicketsView: View {
    @StateObject private var viewModel = InboxViewModel()

    var body: some View {
        Group {
            if viewModel.isLoading && viewModel.items.isEmpty {
                ProgressView("Loading inbox…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.filteredItems.isEmpty {
                emptyState
            } else {
                List {
                    Section {
                        ForEach(viewModel.filteredItems) { item in
                            InboxRow(
                                item: item,
                                isUpdating: viewModel.updatingId == item.id,
                                onMarkReviewed: { Task { await viewModel.markReviewed(item) } },
                                onDismiss: { Task { await viewModel.markDismissed(item) } },
                                onReopen: { Task { await viewModel.reopen(item) } },
                                onDelete: { Task { await viewModel.delete(item) } }
                            )
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        }
                    } header: {
                        filterPills
                            .padding(.bottom, 4)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Inbox")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("", selection: $viewModel.showOnlyOpen) {
                    Text("Open").tag(true)
                    Text("All").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 160)
            }
        }
        .dataRefreshable { await viewModel.load() }
        .task { await viewModel.load() }
        .alert("Error", isPresented: .init(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.error = nil } }
        )) {
            Button("OK") { viewModel.error = nil }
        } message: {
            Text(viewModel.error ?? "")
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

// MARK: - Row

private struct InboxRow: View {
    let item: InboxItem
    let isUpdating: Bool
    let onMarkReviewed: () -> Void
    let onDismiss: () -> Void
    let onReopen: () -> Void
    let onDelete: () -> Void

    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                kindBadge
                Text(item.machineName ?? String(localized: "Unknown machine"))
                    .font(.subheadline.weight(.semibold))
                if !item.isOpen {
                    Text(item.status.rawValue.capitalized)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .clipShape(Capsule())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(item.createdAt, style: .relative)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(item.message)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if let email = item.email {
                Link(destination: URL(string: "mailto:\(email)?subject=\(emailSubject)") ?? URL(string: "https://example.com")!) {
                    Label(email, systemImage: "envelope")
                        .font(.caption)
                }
            }
        }
        .opacity(item.isOpen ? 1.0 : 0.55)
        .swipeActions(edge: .trailing, allowsFullSwipe: item.isOpen) {
            if item.isOpen {
                Button(role: .destructive, action: onDismiss) {
                    Label("Dismiss", systemImage: "xmark.circle")
                }
                Button(action: onMarkReviewed) {
                    Label("Done", systemImage: "checkmark.circle")
                }
                .tint(.green)
            } else {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button(action: onReopen) {
                    Label("Reopen", systemImage: "arrow.uturn.left")
                }
                .tint(.blue)
            }
        }
        .disabled(isUpdating)
        .confirmationDialog(
            Text("Delete Notification", comment: "Confirmation dialog title before deleting an inbox notification"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete", comment: "Confirm inbox item deletion button"), role: .destructive, action: onDelete)
            Button(String(localized: "Cancel", comment: "Cancel inbox item deletion button"), role: .cancel) {}
        }
    }

    private var emailSubject: String {
        let raw = "Re: " + item.kind.rawValue.capitalized
        return raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
    }

    private var kindBadge: some View {
        let (label, color): (LocalizedStringKey, Color) = {
            switch item.kind {
            case .problem:  return ("inbox_kind_problem", .red)
            case .feedback: return ("inbox_kind_feedback", .blue)
            case .wish:     return ("inbox_kind_wish", .orange)
            }
        }()

        return Text(label)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

#Preview {
    NavigationStack {
        InboxView()
    }
}
