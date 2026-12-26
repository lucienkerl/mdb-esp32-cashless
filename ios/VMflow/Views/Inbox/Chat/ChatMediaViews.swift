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

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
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
            }
            .toolbarBackground(.hidden, for: .navigationBar)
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
