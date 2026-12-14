import Foundation

/// Guesses whether a Zoom call is in progress: Zoom keeps an audio output stream
/// running for the whole meeting (even through silence) and none outside one.
/// Debounced so short notification sounds do not count.
public final class MeetingDetector {
    public let appPrefix: String
    public var onChange: ((Bool) -> Void)?
    public private(set) var inMeeting = false

    private let startAfter: TimeInterval
    private let endAfter: TimeInterval
    private var activeSince: Date?
    private var inactiveSince: Date?
    private var timer: DispatchSourceTimer?

    public init(appPrefix: String = "us.zoom", startAfter: TimeInterval = 4, endAfter: TimeInterval = 20) {
        self.appPrefix = appPrefix
        self.startAfter = startAfter
        self.endAfter = endAfter
    }

    public func start() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 2)
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    /// Whether any matching process has an audio output stream running right now.
    public func appIsPlaying() -> Bool {
        ((try? audioProcesses()) ?? []).contains { $0.bundleID.hasPrefix(appPrefix) && $0.isRunningOutput }
    }

    private func poll() {
        update(playing: appIsPlaying(), now: Date())
    }

    /// Separated from polling so the debounce logic can be tested.
    func update(playing: Bool, now: Date) {
        if playing {
            inactiveSince = nil
            activeSince = activeSince ?? now
            if !inMeeting, now.timeIntervalSince(activeSince!) >= startAfter {
                inMeeting = true
                onChange?(true)
            }
        } else {
            activeSince = nil
            inactiveSince = inactiveSince ?? now
            if inMeeting, now.timeIntervalSince(inactiveSince!) >= endAfter {
                inMeeting = false
                onChange?(false)
            }
        }
    }
}
