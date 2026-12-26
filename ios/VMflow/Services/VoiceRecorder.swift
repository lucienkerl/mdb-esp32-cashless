import AVFoundation
import Combine
import UIKit

/// Records one voice message as M4A/AAC. After stopping it waits for a
/// decision: listen, discard or send.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case recording
        case review(URL, ms: Int)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var elapsedMs = 0
    /// 0…1, for the level meter.
    @Published private(set) var level: Double = 0
    @Published var permissionDenied = false
    @Published var failed = false

    private var recorder: AVAudioRecorder?
    private var timer: AnyCancellable?
    private var observers: Set<AnyCancellable> = []
    private var isStarting = false
    /// The chat was closed while the recording was starting.
    private var isAbandoned = false

    override init() {
        super.init()
        let center = NotificationCenter.default
        // A call, or the app going away: keep what was said so far.
        center.publisher(for: AVAudioSession.interruptionNotification)
            .merge(with: center.publisher(for: UIApplication.didEnterBackgroundNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.stop() }
            .store(in: &observers)
    }

    func start() async {
        guard state == .idle, !isStarting else { return }
        isStarting = true
        isAbandoned = false
        defer { isStarting = false }
        guard await AVAudioApplication.requestRecordPermission() else {
            permissionDenied = true
            return
        }
        AudioPlaybackService.shared.stop()
        let url = WhatsAppFiles.newTemp("m4a")
        do {
            // The audio system can take its time; the app must not stand still meanwhile.
            let recorder = try await Task.detached { [weak self] in Started(recorder: try Self.record(to: url, delegate: self)) }.value.recorder
            guard !isAbandoned else {
                recorder.stop()
                recorder.deleteRecording()
                return endSession()
            }
            self.recorder = recorder
        } catch {
            failed = true
            endSession()
            return
        }
        elapsedMs = 0
        state = .recording
        UIApplication.shared.isIdleTimerDisabled = true
        HapticFeedback.light.fire()
        timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.tick() }
    }

    /// Handed over once from the background task, never used from both sides.
    private struct Started: @unchecked Sendable { let recorder: AVAudioRecorder }

    private nonisolated static func record(to url: URL, delegate: AVAudioRecorderDelegate?) throws -> AVAudioRecorder {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record)
        try session.setActive(true)
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        recorder.delegate = delegate
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: Double(WhatsApp.maxVoiceMs) / 1000) else { throw AttachmentError.unreadable }
        return recorder
    }

    private func tick() {
        guard let recorder, recorder.isRecording else { return }
        elapsedMs = Int(recorder.currentTime * 1000)
        recorder.updateMeters()
        level = max(0, min(1, (Double(recorder.averagePower(forChannel: 0)) + 50) / 50))
    }

    func stop() {
        guard state == .recording else { return }
        recorder?.stop()
        finish()
    }

    private func finish() {
        guard state == .recording, let recorder else { return }
        let url = recorder.url
        self.recorder = nil
        endSession()
        Task {
            let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            // Shorter is a slip of the finger.
            if seconds >= 0.5 {
                state = .review(url, ms: Int(seconds * 1000))
            } else {
                try? FileManager.default.removeItem(at: url)
                state = .idle
            }
        }
    }

    func discard() {
        isAbandoned = true
        AudioPlaybackService.shared.stop()
        if let recorder {
            recorder.stop()
            recorder.deleteRecording()
            self.recorder = nil
            endSession()
        }
        if case .review(let url, _) = state { try? FileManager.default.removeItem(at: url) }
        state = .idle
    }

    /// Hands the recording over for sending.
    func take() -> PreparedAttachment? {
        guard case .review(let url, let ms) = state else { return nil }
        AudioPlaybackService.shared.stop()
        state = .idle
        return PreparedAttachment(file: url, kind: .voice, mimeType: "audio/mp4", fileName: "voice.m4a", durationMs: ms)
    }

    private func endSession() {
        timer = nil
        level = 0
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension VoiceRecorder: AVAudioRecorderDelegate {
    /// The maximum length was reached.
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.finish() }
    }
}
