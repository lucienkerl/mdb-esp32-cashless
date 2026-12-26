import SwiftUI

/// One WhatsApp chat. `isInline`: next to the list (iPad), so it brings its
/// own header instead of using the navigation bar.
struct ChatView: View {
    var isInline = false

    @StateObject private var viewModel: ChatViewModel
    @ObservedObject private var service = WhatsAppService.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismissChat
    @State private var isOnScreen = false
    @State private var isAtBottom = true
    @State private var hasNewBelow = false
    @State private var confirmRetry: WAMessage?
    @State private var viewedMedia: WAMessage?
    @State private var machineSheet: MachineSheet?
    @State private var isRenaming = false
    @State private var newName = ""

    private enum MachineSheet: String, Identifiable {
        case assign, open
        var id: String { rawValue }
    }

    init(conversationId: String, isInline: Bool = false) {
        self.isInline = isInline
        _viewModel = StateObject(wrappedValue: ChatViewModel(conversationId: conversationId))
    }

    private var conversation: WAConversation? { service.conversation(viewModel.conversationId) }
    private var name: String { conversation.map(WhatsApp.conversationName) ?? "WhatsApp" }
    private var subtitle: String? {
        guard let conversation else { return nil }
        let number = conversation.waId.map { "+\($0)" }
        let parts = [service.machineName(conversation.machineId), number == name ? nil : number].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            if isInline {
                HStack(spacing: 10) {
                    ChatAvatar(name: name, size: 34)
                    title(alignment: .leading)
                    Spacer()
                    menu.font(.title3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            messageList
        }
        .toolbar {
            if !isInline {
                ToolbarItem(placement: .principal) { title(alignment: .center) }
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
        }
        .modifier(PushedChatChrome(isPushed: !isInline))
        .task { await viewModel.load() }
        .onAppear { isOnScreen = true; updateVisible() }
        .onDisappear {
            isOnScreen = false
            updateVisible()
            AudioPlaybackService.shared.stop()
            service.saveNow()
        }
        .onChange(of: scenePhase) { _, _ in updateVisible() }
        .fullScreenCover(item: $viewedMedia) { MediaViewer(message: $0, file: viewModel.file) }
        .sheet(item: $machineSheet) { sheet in
            switch sheet {
            case .assign:
                MachinePickerSheet(machines: service.machines, selected: conversation?.machineId) { id in
                    viewModel.update(["machine_id": id.map { .string($0) } ?? .null])
                }
            case .open:
                if let id = conversation?.machineId.flatMap(UUID.init) { ChatMachineSheet(machineId: id) }
            }
        }
        .confirmationDialog(
            "Send again?",
            isPresented: Binding(get: { confirmRetry != nil }, set: { if !$0 { confirmRetry = nil } }),
            titleVisibility: .visible,
            presenting: confirmRetry
        ) { message in
            Button("Send again") { viewModel.retry(message) }
            Button("Cancel", role: .cancel) {}
        } message: { message in
            viewModel.colleagueReplied(after: message)
                ? Text("A colleague has replied since. The customer would get both.")
                : Text("WhatsApp did not confirm this message. It may have arrived already and would then be sent twice.")
        }
        .alert("Rename chat", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Save") { viewModel.update(["custom_name": .string(String(newName.prefix(200)))]) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only your team sees this name. Leave it empty to use the customer's own.")
        }
        .alert("Error", isPresented: Binding(get: { viewModel.error != nil }, set: { if !$0 { viewModel.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(verbatim: viewModel.error ?? "")
        }
    }

    private func updateVisible() {
        viewModel.setVisible(isOnScreen && scenePhase == .active)
    }

    // MARK: - Header

    private func title(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(verbatim: name).font(.headline).lineLimit(1)
            if let subtitle {
                Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var menu: some View {
        Menu {
            if let conversation {
                let isDone = conversation.status == .done
                Button { viewModel.update(["status": .string(isDone ? "open" : "done")]) } label: {
                    isDone ? Label("Reopen", systemImage: "arrow.uturn.left") : Label("Mark as done", systemImage: "checkmark.circle")
                }
                Button {
                    viewModel.update(["marked_unread": .bool(true)])
                    // Staying would mark it read again; on the iPad the list sits next to it.
                    if !isInline { dismissChat() }
                } label: { Label("Mark as unread", systemImage: "envelope.badge") }
                if conversation.machineId != nil {
                    Button { machineSheet = .open } label: { Label("Open machine", systemImage: "storefront") }
                }
                Button { machineSheet = .assign } label: {
                    conversation.machineId == nil
                        ? Label("Assign machine", systemImage: "link")
                        : Label("Change machine", systemImage: "link")
                }
                Button {
                    newName = conversation.customName ?? ""
                    isRenaming = true
                } label: { Label("Rename chat", systemImage: "pencil") }
                if let number = conversation.waId, let url = URL(string: "tel:+\(number)") {
                    Link(destination: url) { Label("Call", systemImage: "phone") }
                    Button { UIPasteboard.general.string = "+\(number)" } label: { Label("Copy number", systemImage: "doc.on.doc") }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(Text("Chat options"))
    }

    // MARK: - Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    if viewModel.hasOlder {
                        ProgressView()
                            .padding(8)
                            .onAppear { loadOlder(proxy) }
                    }
                    ForEach(rows) { row in
                        if let date = row.day {
                            Text(verbatim: ChatDates.day(date))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color(.secondarySystemBackground), in: Capsule())
                                .padding(.vertical, 8)
                                .accessibilityAddTraits(.isHeader)
                        }
                        bubble(row.message, proxy)
                    }
                    Color.clear.frame(height: 1).id(bottomId)
                        .onAppear { isAtBottom = true; viewModel.isAtBottom = true; hasNewBelow = false }
                        .onDisappear { isAtBottom = false; viewModel.isAtBottom = false }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .overlay { placeholder }
            .overlay(alignment: .bottomTrailing) {
                if !isAtBottom, !viewModel.messages.isEmpty { toBottomButton(proxy) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ChatComposer(viewModel: viewModel) { scrollToBottom(proxy) }
            }
            .onChange(of: viewModel.messages.last?.id) { _, _ in
                guard let last = viewModel.messages.last else { return }
                if isAtBottom || viewModel.pending(last) != nil {
                    scrollToBottom(proxy)
                } else {
                    hasNewBelow = true
                }
            }
        }
    }

    private let bottomId = "bottom"

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        // After the new row and the keyboard are laid out.
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomId, anchor: .bottom) } }
    }

    private func loadOlder(_ proxy: ScrollViewProxy) {
        guard let first = viewModel.messages.first?.id else { return }
        Task {
            await viewModel.loadOlder()
            // Stay at the message that was on top.
            proxy.scrollTo(first, anchor: .top)
        }
    }

    private func toBottomButton(_ proxy: ScrollViewProxy) -> some View {
        Button { scrollToBottom(proxy) } label: {
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(hasNewBelow ? Color.white : Color.primary)
                .frame(width: 40, height: 40)
                .background(hasNewBelow ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Circle())
                .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
        }
        .padding(12)
        .accessibilityLabel(hasNewBelow ? Text("New messages") : Text("To the newest message"))
    }

    @ViewBuilder
    private var placeholder: some View {
        if viewModel.messages.isEmpty {
            if viewModel.isLoading {
                ProgressView()
            } else if viewModel.loadFailed {
                ContentUnavailableView {
                    Label("Messages could not be loaded", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Try again") { Task { await viewModel.load() } }.buttonStyle(.bordered)
                }
            }
        }
    }

    private struct Row: Identifiable {
        let message: WAMessage
        /// Set on the first message of a day.
        let day: Date?
        var id: String { message.id }
    }

    private var rows: [Row] {
        var last: Date?
        return viewModel.messages.map { message in
            let isNew = last.map { !Calendar.current.isDate($0, inSameDayAs: message.waTimestamp) } ?? true
            last = message.waTimestamp
            return Row(message: message, day: isNew ? message.waTimestamp : nil)
        }
    }

    private func bubble(_ message: WAMessage, _ proxy: ScrollViewProxy) -> some View {
        let windowOpen = WhatsApp.windowLeft(conversation?.lastInboundAt) > 0
            && conversation.map(service.isChannelEnabled) ?? false
        let quoted = message.replyToWamid.map { viewModel.quoted($0) }
        return MessageBubble(
            message: message,
            pending: viewModel.pending(message),
            sender: message.sentBy.flatMap { service.names[$0] },
            quote: quoted.map { MessageQuote(message: $0, customerName: name) },
            windowOpen: windowOpen,
            file: { try await viewModel.file(message) },
            onQuote: { if let id = quoted??.id { withAnimation { proxy.scrollTo(id, anchor: .center) } } },
            onReply: { viewModel.replyTo = message },
            onReact: { viewModel.react(message, $0) },
            onOpen: { viewedMedia = message },
            onReloadMedia: { viewModel.reloadMedia(message) },
            onRetry: { if message.status == .unknown || viewModel.colleagueReplied(after: message) { confirmRetry = message } else { viewModel.retry(message) } },
            onDiscard: { if let clientId = message.clientId { service.discard(clientId) } },
            onError: { viewModel.error = $0 }
        )
        .id(message.id)
    }
}

/// Only a pushed chat may change the navigation and the tab bar.
private struct PushedChatChrome: ViewModifier {
    let isPushed: Bool

    func body(content: Content) -> some View {
        if isPushed {
            content.navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        } else {
            content
        }
    }
}

// MARK: - Machine

private struct MachinePickerSheet: View {
    let machines: [WhatsAppService.Machine]
    let selected: String?
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let hits = query.isEmpty ? machines : machines.filter { $0.name?.localizedCaseInsensitiveContains(query) ?? false }
        NavigationStack {
            List {
                if query.isEmpty { row(nil) { Text("No machine").foregroundStyle(.secondary) } }
                ForEach(hits) { machine in
                    row(machine.id) { Text(verbatim: machine.name ?? "—") }
                }
            }
            .searchable(text: $query, prompt: "Search machines")
            .navigationTitle("Assign machine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ id: String?, @ViewBuilder label: () -> some View) -> some View {
        Button {
            if id != selected { onSelect(id) }
            dismiss()
        } label: {
            HStack {
                label()
                Spacer()
                if id == selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(id == selected ? .isSelected : [])
    }
}

/// The machine page over the chat, so closing it leads back to the answer.
private struct ChatMachineSheet: View {
    let machineId: UUID
    @StateObject private var viewModel = MachineListViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let stats = viewModel.machines.first(where: { $0.id == machineId }) {
                    MachineDetailView(machine: stats.machine, initialStats: stats)
                } else if let error = viewModel.error {
                    ContentUnavailableView("Error", systemImage: "exclamationmark.triangle", description: Text(verbatim: error))
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .task { await viewModel.loadMachines() }
    }
}
