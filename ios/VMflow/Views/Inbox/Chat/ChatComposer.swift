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
                PresenceHint(conversationId: viewModel.conversationId)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let held = viewModel.heldBack.first { heldBackCard(held) }
                if let conversation = viewModel.conversation {
                    let left = WhatsApp.windowLeft(conversation.lastInboundAt)
                    if !service.isChannelEnabled(conversation) {
                        locked(Text("This WhatsApp number is switched off."))
                    } else if WhatsApp.windowNotice(left) == .closed {
                        closedCard(conversation)
                    } else {
                        if WhatsApp.windowNotice(left) == .closing { closingNotice(left) }
                        input
                    }
                } else if !viewModel.isLoading {
                    input
                }
            }
        }
        .background(.bar)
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

    private func closingNotice(_ left: TimeInterval) -> some View {
        let hours = Int(left) / 3600
        let time = hours > 0 ? "\(hours) h \(Int(left) % 3600 / 60) min" : "\(max(1, Int(left) / 60)) min"
        let closes = Self.exactTime(Date().addingTimeInterval(left))
        return Label("Window closes at \(closes) (\(time) left)", systemImage: "clock")
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 6)
    }

    /// "23:41" today, otherwise with the day ("Sun 27.12., 09:12").
    static func exactTime(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).hour().minute())
    }

    /// The 24 h window is over: when the customer last wrote, why, and what it costs.
    private func closedCard(_ conversation: WAConversation) -> some View {
        let name = WhatsApp.conversationName(conversation)
        let headline: Text = conversation.lastInboundAt.map { Text("\(name) last wrote on \(Self.exactTime($0))") }
            ?? Text("\(name) has not written yet")
        return locked(headline.fontWeight(.semibold) + Text(verbatim: "\n")
            + Text("The 24-hour window is closed. Contacting them again needs a template and is charged by Meta (about 5 cents). Templates can be sent in the VMflow web app."))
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
                TextField("Message", text: $text, axis: .vertical)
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
        _ icon: String, _ label: LocalizedStringKey, color: Color = .accentColor, action: @escaping () -> Void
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
        if isShort { return isTyping ? String(localized: "\(list): typing…") : String(localized: "\(list): has it open") }
        if names.count > 1 {
            return isTyping ? String(localized: "\(list) are typing a reply…") : String(localized: "\(list) have this chat open too")
        }
        return isTyping ? String(localized: "\(list) is typing a reply…") : String(localized: "\(list) has this chat open too")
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
