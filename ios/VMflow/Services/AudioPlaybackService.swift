import AVFoundation
import Combine

/// The one player for all voice messages: starting one stops the other.
@MainActor
final class AudioPlaybackService: ObservableObject {
    static let shared = AudioPlaybackService()

    /// Message the player is set to, playing or paused.
    @Published private(set) var currentId: String?
    @Published private(set) var loadingId: String?
    @Published private(set) var failedId: String?
    @Published private(set) var isPlaying = false
    /// Seconds.
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Float

    private static let rates: [Float] = [1, 1.5, 2]
    private static let rateKey = "voice-playback-rate"
    private let player = AVPlayer()
    private var observers: Set<AnyCancellable> = []
    private var isSeeking = false

    private init() {
        let saved = UserDefaults.standard.float(forKey: Self.rateKey)
        rate = Self.rates.contains(saved) ? saved : 1
        player.defaultRate = rate
        player.automaticallyWaitsToMinimizeStalling = false

        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isSeeking, self.currentId != nil, time.isNumeric else { return }
                self.position = time.seconds
            }
        }
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.isPlaying = status != .paused }
            .store(in: &observers)
        let center = NotificationCenter.default
        center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, note.object as? AVPlayerItem === self.player.currentItem, self.currentId != nil else { return }
                self.stop()
            }
            .store(in: &observers)
        // A phone call. Not resumed by itself afterwards.
        center.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init)
                if type == .began { self?.player.pause() }
            }
            .store(in: &observers)
    }

    /// Play or pause. `file` is asked for only when this message is not loaded yet.
    func toggle(_ id: String, file: @escaping () async throws -> URL) {
        if currentId == id {
            isPlaying ? player.pause() : play()
            return
        }
        Task { if await load(id, file: file) { play() } }
    }

    /// `fraction` 0…1; also works before the message was ever played.
    func seek(_ id: String, to fraction: Double, file: @escaping () async throws -> URL) {
        Task {
            if currentId != id { guard await load(id, file: file) else { return } }
            guard duration > 0 else { return }
            position = min(1, max(0, fraction)) * duration
            isSeeking = true
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            isSeeking = false
        }
    }

    func nextRate() {
        let index = Self.rates.firstIndex(of: rate) ?? 0
        rate = Self.rates[(index + 1) % Self.rates.count]
        UserDefaults.standard.set(rate, forKey: Self.rateKey)
        player.defaultRate = rate
        if isPlaying { player.rate = rate }
    }

    func pause() { player.pause() }

    func stop() {
        loadingId = nil
        guard currentId != nil else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentId = nil
        isPlaying = false
        position = 0
        duration = 0
        // Lets music from another app continue.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func load(_ id: String, file: () async throws -> URL) async -> Bool {
        stop()
        failedId = nil
        loadingId = id
        do {
            let url = try await file()
            let asset = AVURLAsset(url: url)
            let length = try await asset.load(.duration).seconds
            // Something else was started or everything was stopped meanwhile.
            guard loadingId == id else { return false }
            loadingId = nil
            let item = AVPlayerItem(asset: asset)
            item.audioTimePitchAlgorithm = .timeDomain
            player.replaceCurrentItem(with: item)
            currentId = id
            duration = length.isFinite ? length : 0
            return true
        } catch {
            if loadingId == id { loadingId = nil; failedId = id }
            return false
        }
    }

    private func play() {
        // .playback: audible with the mute switch on.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        player.play()
    }
}
