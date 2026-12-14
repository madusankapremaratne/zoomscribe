import AVFoundation
import Foundation
import ZoomScribeCore

/// Plays a session: every track's segment files are laid end to end in one composition,
/// and the tracks are mixed, so "Me" and "Others" play together like the call sounded.
@MainActor
final class SessionPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isReady = false

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private(set) var sessionID: String?

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                self.isPlaying = self.player.rate > 0
            }
        }
    }

    func load(_ session: Session) async {
        guard session.id != sessionID else { return }
        pause()
        sessionID = session.id
        isReady = false
        currentTime = 0
        let composition = AVMutableComposition()
        var longest = CMTime.zero
        for track in session.metadata.tracks {
            guard let compositionTrack = composition.addMutableTrack(withMediaType: .audio,
                                                                     preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            var cursor = CMTime.zero
            for file in session.segmentFiles(track) {
                let asset = AVURLAsset(url: file)
                guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                      let range = try? await source.load(.timeRange) else { continue }
                try? compositionTrack.insertTimeRange(range, of: source, at: cursor)
                cursor = cursor + range.duration
            }
            longest = max(longest, cursor)
        }
        guard sessionID == session.id else { return }   // another session was picked meanwhile
        player.replaceCurrentItem(with: AVPlayerItem(asset: composition))
        duration = longest.seconds
        isReady = true
    }

    func play(from seconds: Double? = nil) {
        if let seconds { seek(to: seconds) }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func seek(to seconds: Double) {
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds
    }

    func skip(_ delta: Double) {
        seek(to: min(max(0, currentTime + delta), duration))
    }
}
