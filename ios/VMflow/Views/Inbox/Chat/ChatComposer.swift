import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Input area of a chat: text, attachments, voice recording, and why none of
/// it is possible once the 24 hours are over.
struct ChatComposer: View {
    @ObservedObject var viewModel: ChatViewModel
    let onSent: () -> Void

    @ObservedObject private var service = WhatsAppService.shared
    @StateObject private var recorder = VoiceRecorder()
    @State private var text: String
    @FocusState private var isFocused: Bool
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var preparing: Task<Void, Never>?
    @State private var staged: StagedAttachments?
    /// Newest message on screen when choosing a file or recording began.
    @State private var beganAt: String?
    @State private var showTemplates = false
    @Environment(\.openURL) private var openURL

    init(viewModel: ChatViewModel, onSent: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onSent = onSent
        _text = State(initialValue: WhatsAppService.shared.drafts[viewModel.conversationId] ?? "")
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Counted like the server does.
    private var charactersLeft: Int { WhatsApp.maxText - trimmed.utf16.count }

    /// Working on a reply without typing.
    private var isBusy: Bool { recorder.state != .idle || staged != nil || preparing != nil }

    var body: some View {
        // The window closes while the chat is open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(spacing: 0) {
                Divider()
                if let held = viewModel.heldBack.first { heldBackCard(held) }
                if let conversation = viewModel.conversation {
                    let left = WhatsApp.windowLeft(conversation.lastInboundAt)
                    if !service.isChannelEnabled(conversation) {
                        hintLine(closing: nil)
                        locked(Text("This WhatsApp number is switched off."))
                    } else if WhatsApp.windowNotice(left) == .closed {
                        hintLine(closing: nil)
                        closedCard(conversation)
                    } else {
                        hintLine(closing: WhatsApp.windowNotice(left) == .closing ? left : nil)
                        input
                    }
                } else if !viewModel.isLoading {
                    hintLine(closing: nil)
                    input
                }
            }
        }
        .background(.bar)
        .sheet(isPresented: $showTemplates) {
            TemplateSheet(viewModel: viewModel).presentationDetents([.large])
        }
        .onChange(of: text) { _, value in
            service.setDraft(value, for: viewModel.conversationId, seenId: viewModel.seenId)
            service.noteTyping(!trimmed.isEmpty)
        }
        // A held back text comes back here.
        .onChange(of: service.drafts[viewModel.conversationId]) { _, draft in if (draft ?? "") != text { text = draft ?? "" } }
        .onChange(of: isBusy) { _, busy in service.holdTyping(busy) }
        .onChange(of: viewModel.replyTo?.id) { _, id in if id != nil { isFocused = true } }
        .onDisappear { recorder.discard(); preparing?.cancel(); service.holdTyping(false) }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 10,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            prepare {
                var files: [PreparedAttachment] = []
                for item in items {
                    guard let picked = try await item.loadTransferable(type: PickedMedia.self) else { throw AttachmentError.unreadable }
                    files.append(try await WhatsAppAttachments.prepare(picked.file))
                }
                return files
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            ChatCameraView { capture in
                prepare {
                    switch capture {
                    case .photo(let image): [try await WhatsAppAttachments.prepare(image)]
                    case .video(let url): [try await WhatsAppAttachments.prepare(url)]
                    }
                }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            // Copied right away, the permission ends with this call.
            let copies = urls.map { url -> Result<URL, Error> in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return Result {
                    guard WhatsAppFiles.size(url) <= WhatsApp.maxUploadBytes else { throw AttachmentError.tooLarge }
                    return try WhatsAppFiles.named(url, url.lastPathComponent)
                }
            }
            prepare {
                var files: [PreparedAttachment] = []
                for copy in copies { files.append(try await WhatsAppAttachments.prepare(try copy.get(), asDocument: true)) }
                return files
            }
        }
        .sheet(item: $staged) { staged in
            AttachmentPreviewSheet(items: staged.items) { caption in
                viewModel.send(staged.items, caption: caption, seenId: beganAt)
                onSent()
            }
        }
        .alert("Microphone access is off", isPresented: $recorder.permissionDenied) {
            Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow the microphone for VMflow in Settings to record voice messages.")
        }
        .alert("Recording is not possible right now.", isPresented: $recorder.failed) { Button("OK") {} }
    }

    // MARK: - Notices

    private func heldBackCard(_ held: WAPending) -> some View {
        let name = held.newerReply?.sentBy.flatMap { service.names[$0] }
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verbatim: name.map { String(localized: "\($0) has replied in the meantime. Your message was not sent.") }
                    ?? String(localized: "A colleague has replied in the meantime. Your message was not sent."))
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "person.2.fill").foregroundStyle(.orange)
            }
            if let reply = held.newerReply {
                HStack(spacing: 4) {
                    if reply.type != .text { Image(systemName: reply.type.icon) }
                    if let text = reply.text, !text.isEmpty { Text(verbatim: text).lineLimit(4) } else { Text(reply.type.label) }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { heldBackButtons }
                VStack(alignment: .leading) { heldBackButtons }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var heldBackButtons: some View {
        Button("Don't send") { viewModel.takeBack(viewModel.heldBack) }.buttonStyle(.borderedProminent)
        Button("Send anyway") { service.sendAnyway(viewModel.heldBack) }.buttonStyle(.bordered)
    }

    private func locked(_ reason: Text) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { reason } icon: { Image(systemName: "lock.fill") }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !trimmed.isEmpty {
                // Typed but too late: still there to copy.
                HStack(alignment: .top) {
                    (Text("Draft:").foregroundColor(.orange) + Text(verbatim: " \(trimmed)")).lineLimit(3)
                    Spacer()
                    Button { UIPasteboard.general.string = trimmed } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel(Text("Copy"))
                }
                .font(.subheadline)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One line above the field: when the window closes on the left, who
    /// else reads along on the right. Who is typing shows in the history.
    @ViewBuilder
    private func hintLine(closing left: TimeInterval?) -> some View {
        let readers = ViewingHint.names(service.colleagues(in: viewModel.conversationId))
        if left != nil || !readers.isEmpty {
            HStack(spacing: 8) {
                if let left { closingNotice(left) }
                Spacer(minLength: 0)
                ViewingHint(conversationId: viewModel.conversationId)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        } else {
            // Shows up by itself when a colleague opens the chat.
            ViewingHint(conversationId: viewModel.conversationId)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 14)
        }
    }

    private func closingNotice(_ left: TimeInterval) -> some View {
        let hours = Int(left) / 3600
        let time = hours > 0
            ? String(localized: "\(hours) h \(Int(left) % 3600 / 60) min")
            : String(localized: "\(max(1, Int(left) / 60)) min")
        // Under 4 hours left: the time alone is clear.
        let closes = Date().addingTimeInterval(left).formatted(date: .omitted, time: .shortened)
        return ViewThatFits(in: .horizontal) {
            Label("Closes at \(closes) (\(time) left)", systemImage: "clock")
            Label("Closes at \(closes)", systemImage: "clock")
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.orange)
        .lineLimit(1)
    }

    /// "23:41" today, otherwise with the day ("Sun 27.12., 09:12").
    static func exactTime(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).hour().minute())
    }

    /// The 24 h window is over: when the customer last wrote, what it costs,
    /// and the way to write again.
    private func closedCard(_ conversation: WAConversation) -> some View {
        let name = WhatsApp.conversationName(conversation)
        let headline: Text = conversation.lastInboundAt.map { Text("\(name) last wrote on \(Self.exactTime($0)).") }
            ?? Text("\(name) has not written yet.")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.fill").foregroundStyle(.orange)
                (headline + Text(verbatim: " ") + Text("Writing again is only possible with a template, Meta charges about 5 cents for it."))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !trimmed.isEmpty {
                // Typed but too late: still there to copy.
                HStack(alignment: .top) {
                    (Text("Draft:").foregroundColor(.orange) + Text(verbatim: " \(trimmed)")).lineLimit(3)
                    Spacer()
                    Button { UIPasteboard.general.string = trimmed } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel(Text("Copy"))
                }
                .font(.subheadline)
            }
            Button { showTemplates = true } label: {
                Label("Choose template", systemImage: "text.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(ChatColors.send)
            .disabled(!hasSeen)
            .accessibilityIdentifier("choose-template")
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.35), lineWidth: 0.5))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Input

    private var input: some View {
        VStack(spacing: 8) {
            if let reply = viewModel.replyTo {
                HStack {
                    MessageQuote(message: reply, customerName: viewModel.conversation.map(WhatsApp.conversationName) ?? "")
                    Spacer()
                    Button { viewModel.replyTo = nil } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Cancel reply"))
                }
            }
            if preparing != nil {
                HStack {
                    ProgressView()
                    Text("Preparing file…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { preparing?.cancel(); preparing = nil }
                }
                .font(.subheadline)
            }
            switch recorder.state {
            case .idle: textRow
            case .recording: recordingRow
            case .review(let url, let ms): reviewRow(url, ms)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var textRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                Button { begin(); showPhotos = true } label: { Label("Photos and videos", systemImage: "photo.on.rectangle") }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { begin(); showCamera = true } label: { Label("Camera", systemImage: "camera") }
                }
                Button { begin(); showFiles = true } label: { Label("Document", systemImage: "doc") }
            } label: {
                Image(systemName: "plus").font(.title3).frame(width: 36, height: 36)
            }
            .disabled(preparing != nil || !hasSeen)
            .accessibilityLabel(Text("Attach"))

            VStack(alignment: .trailing, spacing: 2) {
                TextField(placeholder, text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($isFocused)
                    .accessibilityIdentifier("chat-input")
                if charactersLeft < 200 {
                    Text(verbatim: "\(charactersLeft)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(charactersLeft < 0 ? .red : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(.separator), lineWidth: 0.5))

            if trimmed.isEmpty {
                roundButton("mic.fill", "Record voice message") { begin(); Task { await recorder.start() } }
                    .disabled(!hasSeen)
            } else {
                roundButton("arrow.up", "Send", action: send).disabled(charactersLeft < 0 || !hasSeen)
            }
        }
    }

    private var recordingRow: some View {
        HStack(spacing: 12) {
            Button(role: .destructive) { recorder.discard() } label: { Image(systemName: "trash").font(.title3).frame(width: 36, height: 36) }
                .accessibilityLabel(Text("Discard"))
            Circle().fill(.red).frame(width: 10, height: 10)
            Text(verbatim: WhatsApp.formatDuration(recorder.elapsedMs)).monospacedDigit()
            ProgressView(value: recorder.level).tint(.red).accessibilityHidden(true)
            roundButton("stop.fill", "Stop recording", color: .red) { recorder.stop() }
        }
    }

    private func reviewRow(_ url: URL, _ ms: Int) -> some View {
        HStack(spacing: 12) {
            Button(role: .destructive) { recorder.discard() } label: { Image(systemName: "trash").font(.title3).frame(width: 36, height: 36) }
                .accessibilityLabel(Text("Discard"))
            VoicePlayerView(id: url.lastPathComponent, durationMs: ms) { url }
            Spacer(minLength: 0)
            roundButton("arrow.up", "Send") {
                guard let recording = recorder.take() else { return }
                viewModel.send([recording], caption: "", seenId: beganAt)
                onSent()
            }
        }
    }

    private func roundButton(
        _ icon: String, _ label: LocalizedStringKey, color: Color = ChatColors.send, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(color, in: Circle())
        }
        .accessibilityLabel(Text(label))
    }

    private var placeholder: String {
        guard let conversation = viewModel.conversation else { return String(localized: "Message") }
        let name = WhatsApp.conversationName(conversation)
        // A bare number reads badly after "to".
        guard name.contains(where: \.isLetter) else { return String(localized: "Message") }
        return String(localized: "Message to \(name.split(separator: " ").first.map(String.init) ?? name)")
    }

    /// Nobody answers a chat they could not read yet: the server could not tell
    /// either whether a colleague was faster.
    private var hasSeen: Bool { viewModel.seenId != nil || service.draftSeen[viewModel.conversationId] != nil }

    private func begin() { beganAt = viewModel.seenId }

    private func send() {
        guard !trimmed.isEmpty else { return }
        // Saved for sending before the field is emptied.
        viewModel.sendText(trimmed)
        text = ""
        onSent()
    }

    private func prepare(_ work: @escaping () async throws -> [PreparedAttachment]) {
        preparing = Task {
            do {
                let files = try await work()
                if !Task.isCancelled { staged = StagedAttachments(items: files) }
            } catch {
                if !Task.isCancelled {
                    viewModel.error = (error as? AttachmentError ?? .unreadable).errorDescription
                }
            }
            if !Task.isCancelled { preparing = nil }
        }
    }
}

// MARK: - Who else is here

/// "Ben is typing a reply…", nothing when nobody else is here.
struct PresenceHint: View {
    let conversationId: String
    var isShort = false
    @ObservedObject private var service = WhatsAppService.shared

    var body: some View {
        // It runs out by itself when no news comes.
        TimelineView(.periodic(from: .now, by: 3)) { context in
            if let label = WhatsApp.presenceLabel(service.colleagues(in: conversationId, now: context.date)) {
                HStack(spacing: isShort ? 4 : 8) {
                    Image(systemName: label.state == .typing ? "pencil" : "eye")
                    Text(verbatim: text(label.state == .typing, label.names)).lineLimit(isShort ? 1 : 2)
                }
                .font(isShort ? .caption : .subheadline)
                .foregroundStyle(label.state == .typing ? Color.orange : Color.secondary)
            }
        }
    }

    private func text(_ isTyping: Bool, _ names: [String]) -> String {
        let list = names.joined(separator: ", ")
        if isShort {
            let first = names.map { $0.split(separator: " ").first.map(String.init) ?? $0 }.joined(separator: ", ")
            if names.count > 1 {
                return isTyping ? String(localized: "\(first) are typing …") : String(localized: "\(first) are reading along")
            }
            return isTyping ? String(localized: "\(first) is typing …") : String(localized: "\(first) is reading along")
        }
        if names.count > 1 {
            return isTyping ? String(localized: "\(list) are typing a reply…") : String(localized: "\(list) have this chat open too")
        }
        return isTyping ? String(localized: "\(list) is typing a reply…") : String(localized: "\(list) has this chat open too")
    }
}

/// The same colours as the web app: own bubbles green, not the accent blue.
enum ChatColors {
    static let own = Color(light: Color(red: 0.843, green: 0.961, blue: 0.890), dark: Color(red: 0.043, green: 0.310, blue: 0.227))
    static let send = Color(red: 0.114, green: 0.498, blue: 0.306)
    static let unread = Color(red: 0.114, green: 0.498, blue: 0.306)
    /// Tailwind emerald-700 / emerald-300, the web's sender name.
    static let senderName = Color(light: Color(red: 0.016, green: 0.471, blue: 0.341), dark: Color(red: 0.431, green: 0.906, blue: 0.718))
}

private extension Color {
    init(light: Color, dark: Color) {
        self.init(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }
}

/// First names: "Ben" instead of "Ben Beispiel" in the short hints.
private func firstNames(_ list: [WAPresence]) -> [String] {
    list.map { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }
}

/// "Steven reads along": colleagues who have the chat open without typing.
struct ViewingHint: View {
    let conversationId: String
    @ObservedObject private var service = WhatsAppService.shared

    static func names(_ active: [WAPresence]) -> [String] { firstNames(active.filter { $0.state == .viewing }) }

    var body: some View {
        // It runs out by itself when no news comes.
        TimelineView(.periodic(from: .now, by: 3)) { context in
            let names = Self.names(service.colleagues(in: conversationId, now: context.date))
            if !names.isEmpty {
                Label {
                    Text(verbatim: names.count > 1
                         ? String(localized: "\(names.joined(separator: ", ")) are reading along")
                         : String(localized: "\(names[0]) is reading along"))
                        .lineLimit(1)
                } icon: { Image(systemName: "eye") }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("viewing-hint")
            }
        }
    }
}

/// A colleague typing a reply right now, as a bubble on the team's side at
/// the end of the history ("Ben is typing …").
struct TypingBubble: View {
    let conversationId: String
    @ObservedObject private var service = WhatsAppService.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 3)) { context in
            let names = firstNames(service.colleagues(in: conversationId, now: context.date).filter { $0.state == .typing })
            if !names.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: names.count > 1
                         ? String(localized: "\(names.joined(separator: ", ")) are typing …")
                         : String(localized: "\(names[0]) is typing …"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                    TypingDots()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(ChatColors.own.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(ChatColors.send.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 6)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("typing-bubble")
            }
        }
    }
}

private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.15, paused: reduceMotion)) { context in
            let phase = Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 3
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(ChatColors.send)
                        .frame(width: 7, height: 7)
                        .opacity(reduceMotion || i == phase ? 0.9 : 0.35)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Template

/// Writing again after the 24 hours: pick an approved template, fill in its
/// values, see what the customer gets, send (charged by Meta). Web `TemplateDialog.vue`.
struct TemplateSheet: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var service = WhatsAppService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var list: [WATemplate]?
    @State private var failed: String?
    @State private var chosen: WATemplate?
    @State private var values: [String] = []
    @State private var isSending = false

    private var name: String { viewModel.conversation.map(WhatsApp.conversationName) ?? "" }
    private var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
    private var isReady: Bool {
        chosen != nil && values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && !isSending
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label { Text(costNote) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        .font(.subheadline)
                        .listRowBackground(Color.orange.opacity(0.12))
                }
                if let list {
                    if list.isEmpty {
                        Section { Text("No approved template yet. Templates are created in Meta's WhatsApp Manager.").foregroundStyle(.secondary) }
                    } else {
                        Section("Choose template") {
                            ForEach(list) { template in row(template) }
                        }
                    }
                    if let chosen {
                        if !chosen.params.isEmpty {
                            Section {
                                ForEach(chosen.params.indices, id: \.self) { index in
                                    if index < values.count {
                                        LabeledContent {
                                            TextField("Required", text: $values[index])
                                                .frame(minWidth: 120)
                                                .multilineTextAlignment(.trailing)
                                                .onChange(of: values[index]) { _, v in if v.count > 1024 { values[index] = String(v.prefix(1024)) } }
                                        } label: {
                                            // Meta's placeholders are often just numbers.
                                            Text("Value for \("{{\(chosen.params[index])}}")")
                                        }
                                    }
                                }
                            }
                        }
                        Section("What the customer sees") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: WhatsApp.templatePreview(chosen, values))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(ChatColors.own, in: RoundedRectangle(cornerRadius: 12))
                                if !chosen.buttons.isEmpty {
                                    Text(verbatim: chosen.buttons.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                        }
                    }
                } else if failed == nil {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }
                }
                if let failed {
                    Section { Text(verbatim: WAError(code: failed).errorDescription ?? "").foregroundStyle(.red) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: send) {
                    HStack {
                        if isSending { ProgressView().tint(.white) }
                        Text("Send (charged)").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(ChatColors.send)
                .disabled(!isReady)
                .padding()
                .background(.bar)
                .accessibilityIdentifier("send-template")
            }
            .navigationTitle(name.contains(where: \.isLetter) ? Text("Write to \(firstName) again") : Text("Write again"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .interactiveDismissDisabled(isSending)
        .task { await load() }
    }

    private var costNote: LocalizedStringKey {
        switch WhatsApp.templateCostTier(chosen?.category ?? "utility") {
        case .marketing: "Meta charges about 11 cents for a marketing template. It is billed to the payment method of your WhatsApp account."
        case .utility, .authentication: "Meta charges about 5 cents for writing again. It is billed to the payment method of your WhatsApp account."
        }
    }

    private func row(_ template: WATemplate) -> some View {
        Button { pick(template) } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen == template ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(chosen == template ? ChatColors.send : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: template.name).font(.subheadline.weight(.medium))
                    Group {
                        if template.supported {
                            Text(verbatim: "\(template.language) · ") + Text(category(template)) + Text(verbatim: " · ") + Text(price(template))
                        } else {
                            Text("Templates with an image, video, document or variable link cannot be sent from VMflow yet.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!template.supported)
        .opacity(template.supported ? 1 : 0.5)
        .accessibilityAddTraits(chosen == template ? .isSelected : [])
    }

    private func category(_ t: WATemplate) -> LocalizedStringKey {
        switch WhatsApp.templateCostTier(t.category) {
        case .marketing: "Marketing"
        case .authentication: "Sign-in"
        case .utility: "Service"
        }
    }

    private func price(_ t: WATemplate) -> LocalizedStringKey {
        WhatsApp.templateCostTier(t.category) == .marketing ? "about 11 cents" : "about 5 cents"
    }

    private func pick(_ template: WATemplate) {
        chosen = template
        let first = name.contains(where: \.isLetter) && !name.hasPrefix("@") ? firstName : ""
        values = template.params.indices.map { $0 == 0 ? first : "" }
    }

    private func load() async {
        do {
            let all = try await service.templates(viewModel.conversationId)
            list = all
            let usable = all.filter(\.supported)
            if usable.count == 1 { pick(usable[0]) }
        } catch {
            failed = (error as? WAError)?.code ?? "network"
        }
    }

    private func send() {
        guard let chosen, isReady else { return }
        isSending = true
        failed = nil
        let params = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        Task {
            do {
                try await service.sendTemplate(chosen, params: params, in: viewModel.conversationId, seenId: viewModel.seenId)
                dismiss()
            } catch {
                let code = (error as? WAError)?.code
                failed = code ?? "network"
                if code == "newer_reply" { await viewModel.load() }
            }
            isSending = false
        }
    }
}

// MARK: - Attachment preview

struct StagedAttachments: Identifiable {
    let id = UUID()
    let items: [PreparedAttachment]
}

/// Last look before sending, with a caption.
private struct AttachmentPreviewSheet: View {
    let items: [PreparedAttachment]
    let onSend: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var caption = ""

    private var trimmed: String { caption.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            TabView {
                ForEach(items) { item in
                    Group {
                        if item.kind == .document {
                            VStack(spacing: 12) {
                                Image(systemName: "doc.fill").font(.system(size: 64)).foregroundStyle(Color.accentColor)
                                Text(verbatim: item.fileName).font(.headline).multilineTextAlignment(.center)
                                size(item)
                            }
                        } else {
                            VStack(spacing: 8) {
                                ChatImage(id: item.id.uuidString) { item.file }
                                    .scaledToFit()
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                HStack {
                                    if item.kind == .video {
                                        Label { Text(verbatim: WhatsApp.formatDuration(item.durationMs)) } icon: { Image(systemName: "video.fill") }
                                    }
                                    size(item)
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding()
                    .padding(.bottom, items.count > 1 ? 36 : 0)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: items.count > 1 ? .always : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .trailing, spacing: 2) {
                    TextField("Add a caption", text: $caption, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                    if trimmed.utf16.count > WhatsApp.maxCaption - 100 {
                        Text(verbatim: "\(WhatsApp.maxCaption - trimmed.utf16.count)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle(items.count > 1 ? Text("\(items.count) files") : Text("Send file"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        items.forEach { try? FileManager.default.removeItem(at: $0.file) }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { onSend(trimmed); dismiss() }
                        .disabled(trimmed.utf16.count > WhatsApp.maxCaption)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func size(_ item: PreparedAttachment) -> some View {
        Text(verbatim: WhatsApp.formatBytes(WhatsAppFiles.size(item.file), decimal: Locale.current.decimalSeparator ?? "."))
            .foregroundStyle(.secondary)
    }
}

// MARK: - Camera

private struct ChatCameraView: UIViewControllerRepresentable {
    enum Capture { case photo(UIImage), video(URL) }

    let onCapture: (Capture) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeIFrame1280x720
        picker.videoMaximumDuration = 5 * 60
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture) { dismiss() } }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onCapture: (Capture) -> Void
        let onClose: () -> Void

        init(onCapture: @escaping (Capture) -> Void, onClose: @escaping () -> Void) {
            self.onCapture = onCapture
            self.onClose = onClose
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let video = info[.mediaURL] as? URL, let copy = try? WhatsAppFiles.named(video, "video.\(video.pathExtension)") {
                onCapture(.video(copy))
            } else if let image = info[.originalImage] as? UIImage {
                onCapture(.photo(image))
            }
            onClose()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onClose() }
    }
}
