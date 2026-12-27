import AVKit
import SwiftUI

// MARK: - Images

/// Picture of a message, or the first frame of its video. Loaded on first sight.
struct ChatImage: View {
    let id: String
    var thumbPath: String?
    let file: () async throws -> URL

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                Rectangle()
                    .fill(Color(.tertiarySystemFill))
                    .overlay {
                        if failed {
                            Button { failed = false } label: { Image(systemName: "arrow.clockwise").font(.title3) }
                                .accessibilityLabel(Text("Load again"))
                        } else {
                            ProgressView()
                        }
                    }
            }
        }
        .task(id: "\(id)\(failed)") {
            guard image == nil, !failed else { return }
            let url: URL? = if let thumbPath { try? await WhatsAppService.shared.mediaFile(thumbPath) } else { try? await file() }
            guard !Task.isCancelled else { return }
            if let url { image = await WhatsAppThumbnails.load(url) }
            failed = image == nil
        }
    }
}

/// Full screen photo or video with sharing.
struct MediaViewer: View {
    let message: WAMessage
    let file: (WAMessage) async throws -> URL
    /// Answer with a drawing on the picture; nil where that is not possible.
    var onDraw: ((UIImage, String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var drawing = false
    @State private var player: AVPlayer?
    @State private var shareFile: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    ZoomableImage(image: image).ignoresSafeArea()
                } else if let player {
                    VideoPlayer(player: player).ignoresSafeArea(edges: .horizontal)
                } else if let error {
                    ContentUnavailableView {
                        Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle") }
                    } actions: {
                        Button("Try again") { Task { await load() } }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView().tint(.white)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let caption = message.body, !caption.isEmpty {
                    ScrollView { ChatText(text: caption).padding() }
                        .frame(maxHeight: 120)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .background(.black.opacity(0.6))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { if let shareFile { ShareLink(item: shareFile) } }
                if onDraw != nil, image != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { drawing = true } label: { Label("Draw on picture", systemImage: "pencil.tip.crop.circle") }
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .fullScreenCover(isPresented: $drawing) {
            MarkupEditor(load: { try await file(message) }) { image, caption in
                onDraw?(image, caption)
                dismiss()
            }
        }
        .environment(\.colorScheme, .dark)
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        error = nil
        do {
            let url = try await file(message)
            if message.type == .video {
                AudioPlaybackService.shared.stop()
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                try? AVAudioSession.sharedInstance().setActive(true)
                let player = AVPlayer(url: url)
                self.player = player
                player.play()
            } else {
                image = await Task.detached { WhatsAppAttachments.downsample(url, maxEdge: 4096).map { UIImage(cgImage: $0) } }.value
                if image == nil { throw WAError(code: "file_not_found") }
            }
            shareFile = try? WhatsAppFiles.named(url, message.fileName ?? message.type.rawValue)
        } catch {
            self.error = (error as? WAError ?? WAError(code: nil)).localizedDescription
        }
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.maximumZoomScale = 5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = context.coordinator
        let view = context.coordinator.view
        view.image = image
        view.contentMode = .scaleAspectFit
        view.frame = scroll.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.isAccessibilityElement = true
        scroll.addSubview(view)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {}

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let view = UIImageView()

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { view }

        @objc func toggleZoom(_ tap: UITapGestureRecognizer) {
            guard let scroll = tap.view as? UIScrollView else { return }
            if scroll.zoomScale > 1 { return scroll.setZoomScale(1, animated: true) }
            let point = tap.location(in: view)
            scroll.zoom(to: CGRect(x: point.x - 60, y: point.y - 60, width: 120, height: 120), animated: true)
        }
    }
}

// MARK: - Drawing on a picture

/// Shapes drawn on a picture to answer with it, as in WhatsApp and Telegram:
/// "press here". The same tools, colours and sizes as on the web and Android.
enum MarkupTool: String, CaseIterable, Identifiable {
    case pen, arrow, circle
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .pen: "scribble"
        case .arrow: "arrow.up.right"
        case .circle: "circle"
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .circle: "Circle"
        }
    }
}

struct MarkupStroke {
    var tool: MarkupTool
    var color: Int
    /// 0...1 of the picture, so the drawing fits the picture at any size.
    var points: [CGPoint]
}

enum Markup {
    /// Red, yellow, green, blue, white, black.
    static let colors: [UIColor] = [0xFF3B30, 0xFFCC00, 0x34C759, 0x0A84FF, 0xFFFFFF, 0x000000].map { hex in
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// A share of the picture's shorter side, so it looks the same on the phone and in the sent photo.
    static func lineWidth(_ size: CGSize) -> CGFloat { max(2, min(size.width, size.height) * 0.012) }

    /// An arrow or a circle needs a little length; a pen tap is a dot.
    static func isMark(_ stroke: MarkupStroke) -> Bool {
        guard stroke.tool != .pen, let a = stroke.points.first, let b = stroke.points.last else { return !stroke.points.isEmpty }
        return hypot(b.x - a.x, b.y - a.y) > 0.02
    }

    static func path(_ stroke: MarkupStroke, in size: CGSize) -> Path {
        let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        var path = Path()
        guard let a = points.first, let b = points.last else { return path }
        switch stroke.tool {
        case .pen:
            path.move(to: a)
            if points.count == 1 { path.addLine(to: CGPoint(x: a.x + 0.1, y: a.y)) }
            for point in points.dropFirst() { path.addLine(to: point) }
        case .arrow:
            let width = lineWidth(size)
            let length = hypot(b.x - a.x, b.y - a.y)
            let head = max(width * 3.5, min(length * 0.3, width * 7))
            let angle = atan2(b.y - a.y, b.x - a.x)
            path.move(to: a)
            path.addLine(to: b)
            for side in [-0.5, 0.5] {
                path.move(to: b)
                path.addLine(to: CGPoint(x: b.x - head * cos(angle + side), y: b.y - head * sin(angle + side)))
            }
        case .circle:
            path.addEllipse(in: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))
        }
        return path
    }

    /// The picture with the drawing burnt in, at the picture's own size.
    static func render(_ image: UIImage, _ strokes: [MarkupStroke]) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            image.draw(in: CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setLineWidth(lineWidth(size))
            for stroke in strokes {
                cg.setStrokeColor(colors[stroke.color].cgColor)
                cg.addPath(path(stroke, in: size).cgPath)
                cg.strokePath()
            }
        }
    }
}

/// Draw on a picture and send it back as an answer to it.
struct MarkupEditor: View {
    let load: () async throws -> URL
    let onSend: (UIImage, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var error: String?
    @State private var strokes: [MarkupStroke] = []
    @State private var current: MarkupStroke?
    @State private var tool = MarkupTool.pen
    @State private var color = 0
    @State private var caption = ""
    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    canvas(image)
                } else if let error {
                    ContentUnavailableView {
                        Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle") }
                    } actions: {
                        Button("Try again") { Task { await loadImage() } }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView().tint(.white)
                }
            }
            .safeAreaInset(edge: .bottom) { if image != nil { controls } }
            .navigationTitle(Text("Draw on picture"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if strokes.isEmpty { dismiss() } else { confirmDiscard = true } }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { _ = strokes.popLast() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(strokes.isEmpty)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .confirmationDialog("Discard the drawing?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
            }
        }
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled()
        .task { await loadImage() }
    }

    private func canvas(_ image: UIImage) -> some View {
        GeometryReader { geo in
            let fit = AVMakeRect(aspectRatio: image.size, insideRect: CGRect(origin: .zero, size: geo.size))
            ZStack {
                Image(uiImage: image).resizable()
                Canvas { context, size in
                    let style = StrokeStyle(lineWidth: Markup.lineWidth(size), lineCap: .round, lineJoin: .round)
                    for stroke in strokes + [current].compactMap({ $0 }) {
                        context.stroke(Markup.path(stroke, in: size), with: .color(Color(uiColor: Markup.colors[stroke.color])), style: style)
                    }
                }
            }
            .frame(width: fit.width, height: fit.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let point = CGPoint(x: min(max(value.location.x / fit.width, 0), 1),
                                            y: min(max(value.location.y / fit.height, 0), 1))
                        if current == nil {
                            current = MarkupStroke(tool: tool, color: color, points: [point])
                        } else if tool == .pen {
                            current?.points.append(point)
                        } else {
                            current?.points = [current?.points.first ?? point, point]
                        }
                    }
                    .onEnded { _ in
                        if let current, Markup.isMark(current) { strokes.append(current) }
                        current = nil
                    }
            )
            .position(x: fit.midX, y: fit.midY)
            .accessibilityLabel(Text("Picture to draw on"))
        }
        .padding(.vertical, 8)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(MarkupTool.allCases) { item in
                    Button { tool = item } label: {
                        Image(systemName: item.icon)
                            .font(.body.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .foregroundStyle(tool == item ? .black : .white)
                            .background(tool == item ? Color.white : Color.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel(Text(item.label))
                    .accessibilityAddTraits(tool == item ? .isSelected : [])
                }
                Spacer(minLength: 8)
                ForEach(Markup.colors.indices, id: \.self) { index in
                    Button { color = index } label: {
                        Circle()
                            .fill(Color(uiColor: Markup.colors[index]))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1))
                            .padding(3)
                            .overlay(Circle().strokeBorder(.white, lineWidth: color == index ? 2 : 0))
                    }
                    .accessibilityLabel(Text(Self.colorNames[index]))
                    .accessibilityAddTraits(color == index ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                TextField("Add a caption", text: $caption, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                Button(action: send) {
                    Image(systemName: "paperplane.fill")
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(strokes.isEmpty ? AnyShapeStyle(Color.gray) : AnyShapeStyle(ChatColors.send), in: Circle())
                }
                .disabled(strokes.isEmpty || caption.utf16.count > WhatsApp.maxCaption)
                .accessibilityLabel(Text("Send"))
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.black.opacity(0.7))
    }

    private static let colorNames: [LocalizedStringKey] = ["Red", "Yellow", "Green", "Blue", "White", "Black"]

    private func loadImage() async {
        error = nil
        do {
            let url = try await load()
            image = await Task.detached { WhatsAppAttachments.downsample(url, maxEdge: 2560).map { UIImage(cgImage: $0) } }.value
            if image == nil { throw WAError(code: "file_not_found") }
        } catch {
            self.error = (error as? WAError ?? WAError(code: nil)).localizedDescription
        }
    }

    private func send() {
        guard let image else { return }
        onSend(Markup.render(image, strokes), caption.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}

// MARK: - Voice

struct VoicePlayerView: View {
    let id: String
    let durationMs: Int?
    var isVoice = true
    let file: () async throws -> URL

    @ObservedObject private var playback = AudioPlaybackService.shared
    /// Where the finger is while dragging.
    @State private var dragged: Double?

    private var isCurrent: Bool { playback.currentId == id }
    private var totalMs: Int { isCurrent && playback.duration > 0 ? Int(playback.duration * 1000) : durationMs ?? 0 }
    private var fraction: Double {
        dragged ?? (isCurrent && playback.duration > 0 ? min(1, playback.position / playback.duration) : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Button { playback.toggle(id, file: file) } label: {
                    ZStack {
                        if playback.loadingId == id {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: isCurrent && playback.isPlaying ? "pause.fill" : "play.fill")
                        }
                    }
                    .font(.body)
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCurrent && playback.isPlaying ? Text("Pause") : Text("Play"))

                Slider(value: Binding(get: { fraction }, set: { dragged = $0 })) { editing in
                    guard !editing, let target = dragged else { return }
                    playback.seek(id, to: target, file: file)
                    dragged = nil
                }
                .accessibilityLabel(Text("Position"))
                .accessibilityValue(Text(verbatim: WhatsApp.formatDuration(Int(fraction * Double(totalMs)))))
            }
            HStack {
                Image(systemName: isVoice ? "mic.fill" : "music.note")
                Text(verbatim: isCurrent || dragged != nil
                    ? "\(WhatsApp.formatDuration(Int(fraction * Double(totalMs)))) / \(WhatsApp.formatDuration(totalMs))"
                    : WhatsApp.formatDuration(durationMs))
                    .monospacedDigit()
                Spacer()
                if isCurrent {
                    Button(action: playback.nextRate) {
                        Text(verbatim: "\(playback.rate.formatted())×")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Playback speed"))
                    .accessibilityValue(Text(verbatim: "\(playback.rate.formatted())×"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if playback.failedId == id {
                Text("This recording could not be played.").font(.caption).foregroundStyle(.red)
            }
        }
        .frame(minWidth: 200, idealWidth: 240, maxWidth: 280)
    }
}

// MARK: - Location and contacts

struct LocationCard: View {
    let location: WhatsApp.Location
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    if let name = location.name { Text(verbatim: name) } else { Text("Location") }
                    Text(verbatim: location.address ?? String(format: "%.5f, %.5f", location.latitude, location.longitude))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Open in Maps").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                .multilineTextAlignment(.leading)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open() {
        var url = URLComponents(string: "https://maps.apple.com/")!
        url.queryItems = [
            URLQueryItem(name: "ll", value: "\(location.latitude),\(location.longitude)"),
            URLQueryItem(name: "q", value: location.name ?? "\(location.latitude),\(location.longitude)"),
        ]
        if let url = url.url { openURL(url) }
    }
}

struct ContactCards: View {
    let contacts: [WhatsApp.Contact]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(contacts.enumerated()), id: \.offset) { _, contact in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        if !contact.name.isEmpty { Text(verbatim: contact.name).font(.subheadline.weight(.semibold)) }
                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { _, phone in
                            // Digits only: the number is customer input and becomes a tel: address.
                            let digits = phone.filter { $0.isASCII && ($0.isNumber || $0 == "+") }
                            if digits.count >= 3, let url = URL(string: "tel:\(digits)") {
                                Link(destination: url) { Text(verbatim: phone) }.font(.subheadline)
                            } else {
                                Text(verbatim: phone).font(.subheadline)
                            }
                        }
                    }
                }
            }
        }
    }
}
