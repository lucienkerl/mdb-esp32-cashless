import QuickLook
import SwiftUI

/// What a reply refers to; `message` nil = not loaded or gone.
struct MessageQuote: View {
    let message: WAMessage?
    let customerName: String

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(ChatColors.send).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if let message {
                    Group {
                        if message.direction == .outbound { Text("Your team") } else { Text(verbatim: customerName) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ChatColors.senderName)
                }
                HStack(spacing: 4) {
                    if let message, message.type != .text { Image(systemName: message.type.icon) }
                    if let text = message?.body ?? message?.fileName, !text.isEmpty {
                        Text(verbatim: text)
                    } else {
                        Text(message?.type.label ?? "Message")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One message with its content, status and actions.
struct MessageBubble: View {
    let message: WAMessage
    let pending: WAPending?
    /// The colleague who wrote it; nil = the customer or oneself.
    let sender: String?
    let quote: MessageQuote?
    /// The customer can be written to right now.
    let windowOpen: Bool
    /// Place in a run of messages of one side (`WhatsApp.continuesRun`).
    var isFirstInRun = true
    var isLastInRun = true
    let file: () async throws -> URL
    let onQuote: () -> Void
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onOpen: () -> Void
    /// Answer with a drawing on this picture; nil where that is not possible.
    var onDraw: (() -> Void)?
    let onReloadMedia: () -> Void
    let onRetry: () -> Void
    let onDiscard: () -> Void
    let onError: (String) -> Void

    @State private var sharedFile: SharedFile?
    @State private var previewFile: URL?
    @State private var isFetching = false
    @State private var showInfo = false
    @State private var showProblem = false

    @State private var showReactions = false
    /// Swipe to the right to reply, as in WhatsApp.
    @State private var swipe: CGFloat = 0
    @State private var swipeArmed = false
    private static let swipeTrigger: CGFloat = 64
    @State private var showMoreReactions = false

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private var isOwn: Bool { message.direction == .outbound }
    private var hasFile: Bool {
        pending?.fileURL != nil || (WhatsApp.playablePath(message) != nil && (isOwn || message.mediaStatus == .ready))
    }
    private var canAnswer: Bool { windowOpen && message.wamid != nil }

    var body: some View {
        HStack(spacing: 0) {
            if isOwn { Spacer(minLength: 48) }
            VStack(alignment: isOwn ? .trailing : .leading, spacing: 2) {
                bubble
                    .contentShape(.contextMenuPreview, shape)
                    // A double tap gives a thumbs up or takes it back, as in Telegram.
                    .simultaneousGesture(TapGesture(count: 2).onEnded { if canAnswer { react(WhatsApp.quickReaction) } })
                    .contextMenu { actions }
                    .sheet(isPresented: $showMoreReactions) { moreReactionsSheet }
                    .sheet(isPresented: $showInfo) { MessageInfoSheet(messageId: message.id).presentationDetents([.medium, .large]) }
                reactions
                    .animation(.spring(duration: 0.3, bounce: 0.4), value: (message.reactionIn ?? "") + (message.reactionOut ?? ""))
                problem
            }
            .frame(maxWidth: 520, alignment: isOwn ? .trailing : .leading)
            if !isOwn { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity, alignment: isOwn ? .trailing : .leading)
        .offset(x: swipe)
        .background(alignment: .leading) { swipeArrow }
        .gesture(swipeToReply, including: canAnswer ? .all : .subviews)
        .sensoryFeedback(.impact(weight: .medium), trigger: swipeArmed) { _, armed in armed }
        .sheet(item: $sharedFile) { ShareSheet(url: $0.url) }
        .quickLookPreview($previewFile)
    }

    private var bubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                // Who in the team wrote it, inside the bubble like on the web.
                if let sender {
                    Text(verbatim: sender)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ChatColors.senderName)
                        .lineLimit(1)
                        .padding(.bottom, -3)
                }
                if let quote {
                    Button(action: onQuote) {
                        quote
                            .padding(6)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
                content
            }
            footer
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isOwn ? ChatColors.own : Color(.secondarySystemBackground), in: shape)
    }

    /// Round, except on the sender's side where it meets the next bubble of
    /// the run; the last one gets the corner.
    private var shape: UnevenRoundedRectangle {
        let top: CGFloat = isFirstInRun ? 16 : 6
        let bottom: CGFloat = isLastInRun ? 4 : 6
        return isOwn
            ? UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: bottom, topTrailingRadius: top)
            : UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: 16, topTrailingRadius: 16)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch message.type {
        case .text:
            if let body = message.body { ChatText(text: body) }
        case .image, .video:
            media { picture }
            caption
        case .sticker:
            media { ChatImage(id: message.id, file: file).scaledToFit().frame(width: 130, height: 130) }
        case .voice, .audio:
            media {
                VoicePlayerView(id: message.id, durationMs: message.durationMs, isVoice: message.type == .voice, file: file)
            }
            caption
        case .document:
            media { document }
            caption
        case .location:
            if let location = WhatsApp.messageLocation(message.payload) {
                LocationCard(location: location)
            } else {
                unsupported
            }
        case .contacts:
            let contacts = WhatsApp.messageContacts(message.payload)
            if contacts.isEmpty { unsupported } else { ContactCards(contacts: contacts) }
        case .template:
            VStack(alignment: .leading, spacing: 4) {
                Label("Template", systemImage: "text.badge.checkmark").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                caption
            }
        case .unsupported:
            if message.body == nil { unsupported } else { caption }
        }
    }

    @ViewBuilder
    private var caption: some View {
        if let body = message.body, !body.isEmpty { ChatText(text: body) }
    }

    private var unsupported: some View {
        // Same words as the web.
        Text("This kind of message can only be seen in WhatsApp itself.")
            .font(.subheadline)
            .italic()
            .foregroundStyle(.secondary)
    }

    /// The file, or why it is not there (yet).
    @ViewBuilder
    private func media(@ViewBuilder _ ready: () -> some View) -> some View {
        if hasFile {
            ready()
        } else if message.mediaStatus == .pending {
            HStack(spacing: 8) {
                ProgressView()
                Text(message.type.label)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(message.type.label) } icon: { Image(systemName: message.type.icon) }
                    .foregroundStyle(.secondary)
                if message.mediaStatus == .failed, !isOwn {
                    Button(action: onReloadMedia) { Label("Load again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Text("File not available").font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
    }

    /// A tap opens it. Not a `Button`: a button takes the touch and opens the
    /// picture when a swipe to reply ends on it.
    private var picture: some View {
        Group {
            ChatImage(id: message.id, thumbPath: message.thumbPath, file: file)
                .scaledToFill()
                .frame(width: 240, height: 240)
                .overlay {
                    if message.type == .video {
                        Image(systemName: "play.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if message.type == .video, let ms = message.durationMs {
                        Text(verbatim: WhatsApp.formatDuration(ms))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.45), in: Capsule())
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .onTapGesture(perform: onOpen)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(message.type.label))
        .accessibilityAction { onOpen() }
    }

    private var document: some View {
        Button { Task { await openDocument() } } label: {
            HStack(spacing: 10) {
                ZStack {
                    if isFetching { ProgressView() } else { Image(systemName: "doc.fill").foregroundStyle(Color.accentColor) }
                }
                .font(.title3)
                .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    if let name = message.fileName, !name.isEmpty {
                        Text(verbatim: name).lineLimit(2).truncationMode(.middle)
                    } else {
                        Text(message.type.label)
                    }
                    if message.fileSize != nil {
                        Text(verbatim: WhatsApp.formatBytes(message.fileSize, decimal: Locale.current.decimalSeparator ?? "."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
            }
            .font(.subheadline)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFetching)
    }

    private func openDocument() async {
        guard let url = await namedFile() else { return }
        if WhatsApp.canPreview(fileName: url.lastPathComponent) { previewFile = url } else { sharedFile = SharedFile(url: url) }
    }

    private func namedFile() async -> URL? {
        isFetching = true
        defer { isFetching = false }
        do {
            return try WhatsAppFiles.named(await file(), message.fileName ?? (message.type.rawValue))
        } catch {
            onError((error as? WAError ?? WAError(code: "file_not_found")).localizedDescription)
            return nil
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 4) {
            Text(verbatim: ChatDates.time(message.waTimestamp))
            switch WhatsApp.deliveryState(message.status) {
            case .none: EmptyView()
            case .waiting: Image(systemName: "clock").accessibilityLabel(Text("Sending"))
            case .sent: Image(systemName: "checkmark").accessibilityLabel(Text("Sent"))
            case .delivered: DoubleCheck().accessibilityLabel(Text("Delivered"))
            case .read: DoubleCheck().foregroundStyle(Color.accentColor).accessibilityLabel(Text("Read"))
            case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel(Text("Not sent"))
            case .unknown: Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange).accessibilityLabel(Text("Unclear whether it was sent"))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    // MARK: - Swipe to reply

    private var swipeToReply: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                // Only a mostly sideways move to the right, so scrolling stays scrolling.
                let dx = value.translation.width, dy = value.translation.height
                guard dx > 0, dx > abs(dy) * 1.5 || swipe > 0 else { return }
                let pulled = dx < Self.swipeTrigger ? dx : Self.swipeTrigger + (dx - Self.swipeTrigger) * 0.3
                swipe = min(pulled, 100)
                swipeArmed = dx >= Self.swipeTrigger
            }
            .onEnded { _ in
                if swipeArmed { onReply() }
                swipeArmed = false
                withAnimation(.spring(duration: 0.3, bounce: 0.3)) { swipe = 0 }
            }
    }

    private var swipeArrow: some View {
        Image(systemName: "arrowshape.turn.up.left.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(swipeArmed ? .white : .secondary)
            .frame(width: 32, height: 32)
            .background(swipeArmed ? AnyShapeStyle(ChatColors.send) : AnyShapeStyle(Color(.secondarySystemFill)), in: Circle())
            .scaleEffect(swipeArmed ? 1.1 : min(1, swipe / Self.swipeTrigger))
            .opacity(min(1, swipe / 30))
            .padding(.leading, 8)
            .animation(.spring(duration: 0.2), value: swipeArmed)
            .accessibilityHidden(true)
    }

    private var customerReaction: String? { message.reactionIn.flatMap { $0.isEmpty ? nil : $0 } }
    private var teamReaction: String? { message.reactionOut.flatMap { $0.isEmpty ? nil : $0 } }

    /// The same one again takes it back.
    private func react(_ emoji: String) {
        onReact(teamReaction == emoji ? "" : emoji)
    }

    /// On the bubble's edge; tap shows who reacted, and the own one can be taken back there.
    @ViewBuilder
    private var reactions: some View {
        let shown = [customerReaction, teamReaction].compactMap { $0 }
        if !shown.isEmpty {
            Button { showReactions = true } label: {
                HStack(spacing: 2) {
                    Text(verbatim: shown.joined())
                    if shown.count > 1 { Text(verbatim: "2").font(.caption2).foregroundStyle(.secondary) }
                }
                .font(.callout)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color(.systemBackground), in: Capsule())
                .overlay(Capsule().stroke(Color(.separator), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .id(shown.joined())
            .transition(.scale(scale: 0.4).combined(with: .opacity))
            .offset(y: -8)
            .padding(.bottom, -6)
            .padding(.horizontal, 8)
            .accessibilityLabel(Text("Reactions"))
            .accessibilityIdentifier("reaction-chip")
            .sensoryFeedback(.impact(weight: .light), trigger: teamReaction)
            .confirmationDialog(Text("Reactions"), isPresented: $showReactions, titleVisibility: .visible) {
                if let own = teamReaction, canAnswer {
                    Button("Remove \(own)", role: .destructive) { onReact("") }
                }
                Button("Close", role: .cancel) {}
            } message: {
                Text(reactionSummary)
            }
        }
    }

    private var reactionSummary: String {
        var lines: [String] = []
        if let r = customerReaction { lines.append("\(r)  " + String(localized: "Customer")) }
        if let r = teamReaction { lines.append("\(r)  " + String(localized: "You (team)")) }
        return lines.joined(separator: "\n")
    }

    private var moreReactionsSheet: some View {
        NavigationStack {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                ForEach(WhatsApp.quickReactions + WhatsApp.moreReactions, id: \.self) { emoji in
                    Button {
                        showMoreReactions = false
                        react(emoji)
                    } label: {
                        Text(verbatim: emoji)
                            .font(.system(size: 30))
                            .frame(width: 48, height: 48)
                            .background(teamReaction == emoji ? ChatColors.send.opacity(0.2) : .clear, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("React with \(emoji)"))
                }
            }
            .padding()
            .navigationTitle("React")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showMoreReactions = false } } }
        }
        .presentationDetents([.height(390)])
    }

    /// One line under the bubble; what can be done comes on tap.
    @ViewBuilder
    private var problem: some View {
        let state = WhatsApp.deliveryState(message.status)
        if state == .failed || state == .unknown {
            // Held back: the card above the composer asks.
            let canAct = !(pending?.needsDecision ?? false) && (pending != nil || WhatsApp.canRetry(message, windowOpen: windowOpen))
            Button { showProblem = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: state == .unknown ? "questionmark.circle.fill" : "exclamationmark.circle.fill")
                    Group {
                        if state == .unknown { Text("Unclear whether it was sent") } else { Text("Not sent") }
                    }
                    .fontWeight(.semibold)
                    if canAct || detail != nil { Text(verbatim: "·"); Text("Tap for options") }
                }
                .font(.caption)
                .foregroundStyle(state == .unknown ? .orange : .red)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
            }
            .buttonStyle(.plain)
            .disabled(!canAct && detail == nil)
            .accessibilityIdentifier("message-problem")
            .confirmationDialog(
                state == .unknown ? Text("Unclear whether it was sent") : Text("Not sent"),
                isPresented: $showProblem,
                titleVisibility: .visible
            ) {
                if canAct {
                    Button("Send again", action: onRetry)
                    if pending != nil { Button("Discard", role: .destructive, action: onDiscard) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let detail { Text(verbatim: detail) }
            }
        }
    }

    private var detail: String? {
        if case .failed(let code)? = pending?.state { return WAError(code: code).errorDescription }
        return WAError.known(message.errorText) ?? message.errorText
    }

    // MARK: - Actions

    @ViewBuilder
    private var actions: some View {
        if canAnswer {
            // The reaction bar on top of the menu, as in iMessage and WhatsApp.
            ControlGroup {
                ForEach(WhatsApp.quickReactions, id: \.self) { emoji in
                    Button { react(emoji) } label: { Text(verbatim: emoji) }
                        .accessibilityLabel(Text("React with \(emoji)"))
                }
            }
            .controlGroupStyle(.palette)
            // A palette keeps the menu open by default; a reaction is done with one tap.
            .menuActionDismissBehavior(.enabled)
            // A palette holds six; the rest are one line below.
            Button { showMoreReactions = true } label: { Label("More emojis", systemImage: "face.smiling") }
            Button(action: onReply) { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            if let onDraw, message.type == .image, hasFile {
                Button(action: onDraw) { Label("Draw on picture", systemImage: "pencil.tip.crop.circle") }
            }
        }
        if let body = message.body, !body.isEmpty {
            Button { UIPasteboard.general.string = body } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
        if hasFile {
            Button { Task { if let url = await namedFile() { sharedFile = SharedFile(url: url) } } } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        // Only what the server knows: a message still being sent has no info yet.
        if pending == nil {
            Button { showInfo = true } label: { Label("Info", systemImage: "info.circle") }
        }
    }
}

/// The message menu's "Info": exact times, delivery status and who in the
/// team read it when (web `MessageInfoDialog.vue`).
struct MessageInfoSheet: View {
    let messageId: String
    @Environment(\.dismiss) private var dismiss
    @State private var info: WAMessageInfo?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let info {
                    content(info)
                } else if failed {
                    ContentUnavailableView("Could not load the details.", systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(Text("Message info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            do { info = try await WhatsAppService.shared.messageInfo(messageId) } catch { failed = true }
        }
    }

    @ViewBuilder
    private func content(_ info: WAMessageInfo) -> some View {
        let me = WhatsAppService.shared.currentUserId
        let readers = info.readers(me: me)
        let name = { (m: WAMessageInfo.Member) -> String in m.userId == me ? String(localized: "You") : m.name }
        List {
            Section {
                ForEach(info.timeline) { event in
                    LabeledContent {
                        Text(event.at.formatted(date: .abbreviated, time: .standard))
                    } label: {
                        Text(Self.eventLabel(event.kind))
                    }
                }
                if let sender = info.members.first(where: { $0.userId == info.sentBy }) {
                    LabeledContent { Text(verbatim: name(sender)) } label: { Text("Written by") }
                }
                if info.status == "failed", let error = info.errorText {
                    Text(verbatim: WAError.known(error) ?? error).foregroundStyle(.red)
                }
            }
            Section {
                if readers.read.isEmpty {
                    Text("Nobody yet").foregroundStyle(.secondary)
                }
                ForEach(readers.read) { m in
                    LabeledContent {
                        Text(WhatsApp.parseTimestamp(m.readAt ?? "")?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    } label: {
                        Label { Text(verbatim: name(m)) } icon: { Image(systemName: "checkmark").foregroundStyle(.green) }
                    }
                }
            } header: { Text("Read in the team") }
            if !readers.notYet.isEmpty {
                Section {
                    ForEach(readers.notYet) { m in
                        Label { Text(verbatim: name(m)) } icon: { Image(systemName: "clock").foregroundStyle(.secondary) }
                    }
                } header: { Text("Not read yet") }
            }
        }
    }

    private static func eventLabel(_ kind: String) -> LocalizedStringKey {
        switch kind {
        case "customerSent": "Sent by the customer"
        case "received": "Received by VMflow"
        case "written": "Written"
        case "sent": "Sent"
        case "delivered": "Delivered"
        case "read": "Read by the customer"
        case "played": "Played by the customer"
        case "failed": "Not sent"
        default: "Unclear whether it was sent"
        }
    }
}

private struct DoubleCheck: View {
    var body: some View {
        HStack(spacing: -5) {
            Image(systemName: "checkmark")
            Image(systemName: "checkmark")
        }
        .accessibilityElement(children: .ignore)
    }
}

/// Untrusted text: shown as it is, only http(s) links can be tapped.
struct ChatText: View {
    let text: String

    var body: some View {
        Text(attributed).fixedSize(horizontal: false, vertical: true)
    }

    private var attributed: AttributedString {
        WhatsApp.linkParts(text).reduce(into: AttributedString()) { result, part in
            var piece = AttributedString(part.text)
            if let url = part.href.flatMap({ URL(string: $0) }) {
                piece.link = url
                piece.underlineStyle = .single
            }
            result += piece
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
