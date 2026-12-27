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
    case select, pen, arrow, circle
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .select: "hand.point.up.left"
        case .pen: "scribble"
        case .arrow: "arrow.up.right"
        case .circle: "circle"
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .select: "Select"
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .circle: "Circle"
        }
    }
}

struct MarkupStroke: Equatable {
    /// Never `.select`.
    var tool: MarkupTool
    var color: Int
    /// 0...1 of the picture, so the drawing fits the picture at any size.
    var points: [CGPoint]
}

/// Every change keeps the drawing before it, so it can be taken back and done again.
struct MarkupHistory {
    private(set) var strokes: [MarkupStroke] = []
    private var undoStack: [[MarkupStroke]] = []
    private var redoStack: [[MarkupStroke]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func commit(_ next: [MarkupStroke]) {
        undoStack.append(strokes)
        redoStack = []
        strokes = next
    }

    mutating func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(strokes)
        strokes = last
    }

    mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(strokes)
        strokes = next
    }
}

enum Markup {
    /// Red, yellow, green, blue, white, black.
    /// Typed and split up on purpose: as one untyped literal-and-map expression the
    /// Release (archive) build gave up type-checking it and the App Store build failed.
    static let colors: [UIColor] = ([0xFF3B30, 0xFFCC00, 0x34C759, 0x0A84FF, 0xFFFFFF, 0x000000] as [UInt32]).map(color)

    private static func color(_ hex: UInt32) -> UIColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255
        let green = CGFloat((hex >> 8) & 0xFF) / 255
        let blue = CGFloat(hex & 0xFF) / 255
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    /// A share of the picture's shorter side, so it looks the same on the phone and in the sent photo.
    static func lineWidth(_ size: CGSize) -> CGFloat { max(2, min(size.width, size.height) * 0.012) }

    /// An arrow or a circle needs a little length; a pen tap is a dot.
    static func isMark(_ stroke: MarkupStroke) -> Bool {
        guard stroke.tool != .pen, let a = stroke.points.first, let b = stroke.points.last else { return !stroke.points.isEmpty }
        return hypot(b.x - a.x, b.y - a.y) > 0.02
    }

    /// The lines a stroke is made of, in points of `size`; a circle as 64 points round.
    static func lines(_ stroke: MarkupStroke, in size: CGSize) -> [[CGPoint]] {
        let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        guard let a = points.first, let b = points.last else { return [] }
        switch stroke.tool {
        case .select, .pen:
            return [points.count == 1 ? [a, CGPoint(x: a.x + 0.1, y: a.y)] : points]
        case .arrow:
            let width = lineWidth(size)
            let length = hypot(b.x - a.x, b.y - a.y)
            let head = max(width * 3.5, min(length * 0.3, width * 7))
            let angle = atan2(b.y - a.y, b.x - a.x)
            let wing = { (side: CGFloat) in CGPoint(x: b.x - head * cos(angle + side), y: b.y - head * sin(angle + side)) }
            return [[a, b], [b, wing(-0.5)], [b, wing(0.5)]]
        case .circle:
            let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2
            return [(0...64).map { i in
                let t = CGFloat(i) / 64 * 2 * .pi
                return CGPoint(x: center.x + rx * cos(t), y: center.y + ry * sin(t))
            }]
        }
    }

    static func path(_ stroke: MarkupStroke, in size: CGSize) -> Path {
        var path = Path()
        if stroke.tool == .circle, let a = stroke.points.first, let b = stroke.points.last {
            path.addEllipse(in: CGRect(x: min(a.x, b.x) * size.width, y: min(a.y, b.y) * size.height,
                                       width: abs(b.x - a.x) * size.width, height: abs(b.y - a.y) * size.height))
            return path
        }
        for line in lines(stroke, in: size) { path.addLines(line) }
        return path
    }

    /// The topmost stroke within `tolerance` of `point` (in points of `size`).
    static func hit(_ strokes: [MarkupStroke], at point: CGPoint, in size: CGSize, tolerance: CGFloat) -> Int? {
        for index in strokes.indices.reversed() {
            for line in lines(strokes[index], in: size) {
                let near = line.count == 1
                    ? hypot(point.x - line[0].x, point.y - line[0].y) <= tolerance
                    : zip(line, line.dropFirst()).contains { distance(point, $0, $1) <= tolerance }
                if near { return index }
            }
        }
        return nil
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// `offset` as shares of the picture, like the points.
    static func moved(_ stroke: MarkupStroke, by offset: CGSize) -> MarkupStroke {
        var stroke = stroke
        stroke.points = stroke.points.map { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
        return stroke
    }

    /// Box round a stroke, with room for the line itself.
    static func bounds(_ stroke: MarkupStroke, in size: CGSize) -> CGRect {
        let points = lines(stroke, in: size).flatMap { $0 }
        guard let first = points.first else { return .null }
        let box = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        return box.insetBy(dx: -(lineWidth(size) / 2 + 6), dy: -(lineWidth(size) / 2 + 6))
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
    @State private var history = MarkupHistory()
    @State private var current: MarkupStroke?
    /// With "select": the stroke picked to move, recolour or delete.
    @State private var selected: Int?
    /// Where the picked stroke is while it is dragged; committed when let go.
    @State private var dragged: [MarkupStroke]?
    @State private var tool = MarkupTool.pen
    @State private var color = 0
    @State private var caption = ""
    @State private var confirmDiscard = false
    @FocusState private var captionFocused: Bool

    private var strokes: [MarkupStroke] { history.strokes }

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
                ToolbarItemGroup(placement: .primaryAction) {
                    if selected != nil {
                        Button(role: .destructive, action: deleteSelected) { Label("Delete", systemImage: "trash") }
                            .tint(.red)
                    }
                    Button { selected = nil; history.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!history.canUndo)
                    Button { selected = nil; history.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                        .disabled(!history.canRedo)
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
                    let shown = dragged ?? strokes
                    let style = StrokeStyle(lineWidth: Markup.lineWidth(size), lineCap: .round, lineJoin: .round)
                    for stroke in shown + [current].compactMap({ $0 }) {
                        context.stroke(Markup.path(stroke, in: size), with: .color(Color(uiColor: Markup.colors[stroke.color])), style: style)
                    }
                    if let selected, shown.indices.contains(selected) {
                        context.stroke(Path(Markup.bounds(shown[selected], in: size)), with: .color(.white),
                                       style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    }
                }
            }
            .frame(width: fit.width, height: fit.height)
            .contentShape(Rectangle())
            .gesture(drawing(in: fit.size))
            .position(x: fit.midX, y: fit.midY)
            .accessibilityLabel(Text("Picture to draw on"))
        }
        .padding(.vertical, 8)
    }

    private func drawing(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                captionFocused = false
                let point = CGPoint(x: min(max(value.location.x / size.width, 0), 1),
                                    y: min(max(value.location.y / size.height, 0), 1))
                if tool == .select {
                    // The first touch picks the stroke under the finger, or lets go of it.
                    if dragged == nil {
                        selected = Markup.hit(strokes, at: value.startLocation, in: size, tolerance: 22)
                        dragged = strokes
                    }
                    if let selected {
                        let offset = CGSize(width: value.translation.width / size.width, height: value.translation.height / size.height)
                        dragged = strokes.enumerated().map { $0.offset == selected ? Markup.moved($0.element, by: offset) : $0.element }
                    }
                    return
                }
                if current == nil {
                    current = MarkupStroke(tool: tool, color: color, points: [point])
                } else if tool == .pen {
                    current?.points.append(point)
                } else {
                    current?.points = [current?.points.first ?? point, point]
                }
            }
            .onEnded { value in
                if tool == .select {
                    if let dragged, selected != nil, value.translation != .zero { history.commit(dragged) }
                    dragged = nil
                    return
                }
                if let current, Markup.isMark(current) { history.commit(strokes + [current]) }
                current = nil
            }
    }

    private func deleteSelected() {
        guard let selected, strokes.indices.contains(selected) else { return }
        var next = strokes
        next.remove(at: selected)
        history.commit(next)
        self.selected = nil
    }

    private func pick(_ index: Int) {
        color = index
        guard let selected, strokes.indices.contains(selected), strokes[selected].color != index else { return }
        var next = strokes
        next[selected].color = index
        history.commit(next)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(MarkupTool.allCases) { item in
                    Button { tool = item; if item != .select { selected = nil } } label: {
                        Image(systemName: item.icon)
                            .font(.body.weight(.semibold))
                            .frame(width: 36, height: 36)
                            .foregroundStyle(tool == item ? .black : .white)
                            .background(tool == item ? Color.white : Color.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel(Text(item.label))
                    .accessibilityAddTraits(tool == item ? .isSelected : [])
                }
                Spacer(minLength: 6)
                ForEach(Markup.colors.indices, id: \.self) { index in
                    Button { pick(index) } label: {
                        Circle()
                            .fill(Color(uiColor: Markup.colors[index]))
                            .frame(width: 22, height: 22)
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
                    .focused($captionFocused)
                // Next to the field, not above the keyboard: a keyboard toolbar
                // floats over this bar and hid the field.
                if captionFocused {
                    Button { captionFocused = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel(Text("Done"))
                }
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
