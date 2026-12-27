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
    @State private var newBelow = 0
    /// Where "2 new messages" goes: the first message unread when the chat opened.
    @State private var firstUnreadId: String?
    @State private var unreadAtOpen: Int?
    @State private var confirmRetry: WAMessage?
    @State private var viewedMedia: WAMessage?
    /// The picture someone draws on to answer with it.
    @State private var drawnOn: WAMessage?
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
    /// The number under the name, unless the name is the number.
    private var number: String? {
        guard let waId = conversation?.waId else { return nil }
        let formatted = WhatsApp.formatPhone(waId)
        return name.filter(\.isNumber) == waId ? nil : formatted
    }

    var body: some View {
        VStack(spacing: 0) {
            EdgeOnlyBackSwipe().frame(width: 0, height: 0)
            if isInline {
                HStack(spacing: 10) {
                    ChatAvatar(name: name, key: conversation?.id, size: 34)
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
        .task {
            unreadAtOpen = unreadAtOpen ?? conversation?.unreadCount
            await viewModel.load()
            placeDivider()
        }
        .onAppear { isOnScreen = true; updateVisible() }
        .onDisappear {
            isOnScreen = false
            updateVisible()
            AudioPlaybackService.shared.stop()
            service.saveNow()
        }
        .onChange(of: scenePhase) { _, _ in updateVisible() }
        .fullScreenCover(item: $viewedMedia) { message in
            MediaViewer(message: message, file: viewModel.file,
                        onDraw: canDraw(on: message) ? { image, caption in answer(message, with: image, caption: caption) } : nil)
        }
        .fullScreenCover(item: $drawnOn) { message in
            MarkupEditor(load: { try await viewModel.file(message) }) { image, caption in
                answer(message, with: image, caption: caption)
            }
        }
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
        HStack(spacing: 8) {
            if !isInline { ChatAvatar(name: name, key: conversation?.id, size: 30) }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    machinePill
                    if let number, conversation?.machineId == nil {
                        Text(verbatim: number).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }

    /// Which machine the chat is about; tapping it changes it.
    private var machinePill: some View {
        let machine = service.machineName(conversation?.machineId)
        return Button { machineSheet = .assign } label: {
            HStack(spacing: 3) {
                Image(systemName: "storefront")
                Text(verbatim: machine ?? String(localized: "Assign machine")).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(machine == nil ? Color.secondary : Color.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(machine.map { Text("Machine: \($0)") } ?? Text("Assign machine"))
        .accessibilityHint(Text("Change machine"))
        .accessibilityIdentifier("chat-machine")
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
                LazyVStack(spacing: 0) {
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
                        if row.message.id == firstUnreadId, let count = unreadAtOpen, count > 0 {
                            newDivider(count)
                        }
                        bubble(row, proxy)
                            .padding(.top, row.continues ? 2 : (row.day == nil ? 8 : 0))
                    }
                    TypingBubble(conversationId: viewModel.conversationId)
                    Color.clear.frame(height: 1).id(bottomId)
                        .onAppear { isAtBottom = true; viewModel.isAtBottom = true; newBelow = 0 }
                        .onDisappear { isAtBottom = false; viewModel.isAtBottom = false }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // A tap into the history puts the keyboard away, as in WhatsApp.
            .simultaneousGesture(TapGesture().onEnded {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            })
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
                } else if last.direction == .inbound {
                    newBelow += 1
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
                .foregroundStyle(Color.primary)
                .frame(width: 40, height: 40)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().stroke(Color(.separator), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                .overlay(alignment: .topTrailing) {
                    if newBelow > 0 {
                        Text(verbatim: "\(newBelow)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(ChatColors.unread, in: Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
        }
        .padding(12)
        .accessibilityLabel(newBelow > 0 ? Text("\(newBelow) new messages") : Text("To the newest message"))
    }

    private func newDivider(_ count: Int) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(ChatColors.send.opacity(0.35)).frame(height: 1)
            Text(count == 1 ? "1 new message" : "\(count) new messages")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ChatColors.send)
                .fixedSize()
            Rectangle().fill(ChatColors.send.opacity(0.35)).frame(height: 1)
        }
        .padding(.vertical, 10)
        .accessibilityAddTraits(.isHeader)
    }

    /// Once, when the chat opens: before the oldest of the unread customer messages.
    private func placeDivider() {
        guard firstUnreadId == nil, let count = unreadAtOpen, count > 0 else { return }
        let inbound = viewModel.messages.filter { $0.direction == .inbound }
        guard inbound.count >= count else { return }
        firstUnreadId = inbound[inbound.count - count].id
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
        let previous: WAMessage?
        /// Same run as the message before / after (`WhatsApp.continuesRun`).
        let continues: Bool
        var continued: Bool
        var id: String { message.id }
    }

    private var rows: [Row] {
        let list = viewModel.messages
        var rows: [Row] = []
        for (index, message) in list.enumerated() {
            let previous = index > 0 ? list[index - 1] : nil
            let isNewDay = previous.map { !Calendar.current.isDate($0.waTimestamp, inSameDayAs: message.waTimestamp) } ?? true
            // The divider breaks a run.
            let continues = WhatsApp.continuesRun(previous, message) && message.id != firstUnreadId
            if continues, !rows.isEmpty { rows[rows.count - 1].continued = true }
            rows.append(Row(message: message, day: isNewDay ? message.waTimestamp : nil, previous: previous, continues: continues, continued: false))
        }
        return rows
    }

    /// Who in the team wrote it, once per run of replies, as on the web: also
    /// one's own ("You" when the name is not known).
    private func sender(_ message: WAMessage, after previous: WAMessage?) -> String? {
        guard message.direction == .outbound, let by = message.sentBy else { return nil }
        if previous?.direction == .outbound, previous?.sentBy == by { return nil }
        return service.names[by] ?? (by == service.userId ? String(localized: "You") : nil)
    }

    private func canDraw(on message: WAMessage) -> Bool {
        message.type == .image && message.wamid != nil
            && WhatsApp.windowLeft(conversation?.lastInboundAt) > 0
            && conversation.map(service.isChannelEnabled) ?? false
    }

    /// The drawing goes out as a photo that quotes the picture it was drawn on.
    private func answer(_ message: WAMessage, with image: UIImage, caption: String) {
        Task {
            do {
                let item = try await WhatsAppAttachments.prepare(image)
                viewModel.replyTo = message
                viewModel.send([item], caption: caption, seenId: viewModel.seenId)
            } catch {
                viewModel.error = (error as? AttachmentError ?? .unreadable).errorDescription
            }
        }
    }

    private func bubble(_ row: Row, _ proxy: ScrollViewProxy) -> some View {
        let message = row.message
        let windowOpen = WhatsApp.windowLeft(conversation?.lastInboundAt) > 0
            && conversation.map(service.isChannelEnabled) ?? false
        let quoted = message.replyToWamid.map { viewModel.quoted($0) }
        return MessageBubble(
            message: message,
            pending: viewModel.pending(message),
            sender: sender(row.message, after: row.previous),
            quote: quoted.map { MessageQuote(message: $0, customerName: name) },
            windowOpen: windowOpen,
            isFirstInRun: !row.continues,
            isLastInRun: !row.continued,
            file: { try await viewModel.file(message) },
            onQuote: { if let id = quoted??.id { withAnimation { proxy.scrollTo(id, anchor: .center) } } },
            onReply: { viewModel.replyTo = message },
            onReact: { viewModel.react(message, $0) },
            onOpen: { viewedMedia = message },
            onDraw: windowOpen && message.wamid != nil ? { drawnOn = message } : nil,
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

/// In a chat a sideways swipe on a message replies (as in WhatsApp), so going back
/// stays on the screen edge: iOS 26's swipe-back from anywhere is off while the chat shows.
private struct EdgeOnlyBackSwipe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            contentPop(enabled: false)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            contentPop(enabled: true)
        }
        private func contentPop(enabled: Bool) {
            if #available(iOS 26, *) { navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = enabled }
        }
    }
}
