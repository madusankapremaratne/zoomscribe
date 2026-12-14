import Foundation

/// Where ZoomScribe keeps its data. Matches zoomscribe.py: `$ZOOMSCRIBE_HOME` or `~/ZoomScribe`.
public struct ZoomScribePaths: Sendable {
    public let home: URL

    public init(home: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let home {
            self.home = home
        } else if let env = environment["ZOOMSCRIBE_HOME"], !env.isEmpty {
            self.home = URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        } else {
            self.home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ZoomScribe")
        }
    }

    public var sessions: URL { home.appendingPathComponent("sessions", isDirectory: true) }
    public var vocabulary: URL { home.appendingPathComponent("vocabulary.txt") }
    public var corrections: URL { home.appendingPathComponent("corrections.tsv") }

    /// Creates the folder and starter vocabulary/corrections files if they do not exist.
    public func ensureDefaultFiles() {
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: vocabulary.path) {
            try? Vocabulary.defaultFile.write(to: vocabulary, atomically: true, encoding: .utf8)
        }
        if !FileManager.default.fileExists(atPath: corrections.path) {
            try? Corrections.defaultFile.write(to: corrections, atomically: true, encoding: .utf8)
        }
    }
}

/// One audio track of a session. `folder` is relative to the session folder;
/// "" keeps the remote track in the session root so zoomscribe.py can transcribe it.
public struct Track: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case others, me }
    public var role: Role
    public var folder: String

    public init(role: Role, folder: String) {
        self.role = role
        self.folder = folder
    }

    public static let others = Track(role: .others, folder: "")
    public static let me = Track(role: .me, folder: "mic")

    public var speakerLabel: String { role == .me ? "Me" : "Others" }
}

public enum SessionState: String, Codable, Sendable {
    case recording, recorded, interrupted, transcribing, transcribed, failed
}

/// Contents of `session.json` in each session folder.
public struct SessionMetadata: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var endedAt: Date?
    public var state: SessionState
    public var tracks: [Track]
    public var durationSeconds: Double
    public var source: String
    public var model: String?
    public var error: String?
    /// Set when the audio was removed by the retention setting; transcripts are kept.
    public var audioDeleted: Bool?

    public init(id: String, title: String, createdAt: Date, state: SessionState, tracks: [Track],
                durationSeconds: Double = 0, source: String = "us.zoom") {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.state = state
        self.tracks = tracks
        self.durationSeconds = durationSeconds
        self.source = source
    }
}

public struct Session: Identifiable, Hashable, Sendable {
    public var metadata: SessionMetadata
    public let folder: URL
    public var id: String { metadata.id }

    public func trackFolder(_ track: Track) -> URL {
        track.folder.isEmpty ? folder : folder.appendingPathComponent(track.folder, isDirectory: true)
    }

    /// `seg_*.wav` files of a track, in order.
    public func segmentFiles(_ track: Track) -> [URL] {
        let dir = trackFolder(track)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix("seg_") && $0.hasSuffix(".wav") }.sorted()
            .map { dir.appendingPathComponent($0) }
    }

    public var transcriptMarkdown: URL { folder.appendingPathComponent("transcript.md") }
    public var transcriptSRT: URL { folder.appendingPathComponent("transcript.srt") }
    public var transcriptText: URL { folder.appendingPathComponent("transcript.txt") }
    public var transcriptJSON: URL { folder.appendingPathComponent("transcript.json") }
}

/// Reads and writes session folders under `<home>/sessions`.
public final class SessionStore: @unchecked Sendable {
    public let paths: ZoomScribePaths
    private let fileManager = FileManager.default

    public init(paths: ZoomScribePaths = ZoomScribePaths()) {
        self.paths = paths
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Creates a new session folder named like zoomscribe.py does (`YYYYMMDD-HHMM`),
    /// with a numeric suffix if that name is taken.
    public func create(at date: Date = Date(), tracks: [Track] = [.others, .me], source: String = "us.zoom") throws -> Session {
        try fileManager.createDirectory(at: paths.sessions, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let base = formatter.string(from: date)
        var id = base
        var n = 2
        while fileManager.fileExists(atPath: paths.sessions.appendingPathComponent(id).path) {
            id = "\(base)-\(n)"
            n += 1
        }
        let folder = paths.sessions.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        let title = DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
        let session = Session(metadata: SessionMetadata(id: id, title: "Call, \(title)", createdAt: date,
                                                        state: .recording, tracks: tracks, source: source),
                              folder: folder)
        for track in tracks where !track.folder.isEmpty {
            try fileManager.createDirectory(at: session.trackFolder(track), withIntermediateDirectories: true)
        }
        try save(session)
        return session
    }

    public func save(_ session: Session) throws {
        let data = try Self.encoder.encode(session.metadata)
        try data.write(to: session.folder.appendingPathComponent("session.json"), options: .atomic)
    }

    public func load(folder: URL) -> Session? {
        let file = folder.appendingPathComponent("session.json")
        if let data = try? Data(contentsOf: file),
           let metadata = try? Self.decoder.decode(SessionMetadata.self, from: data) {
            return Session(metadata: metadata, folder: folder)
        }
        return legacySession(folder: folder)
    }

    /// Folders recorded by zoomscribe.py have WAVs but no session.json.
    private func legacySession(folder: URL) -> Session? {
        let probe = Session(metadata: SessionMetadata(id: folder.lastPathComponent, title: folder.lastPathComponent,
                                                      createdAt: Date(), state: .recorded, tracks: [.others]),
                            folder: folder)
        let segments = probe.segmentFiles(.others)
        guard !segments.isEmpty else { return nil }
        var metadata = probe.metadata
        let attributes = try? fileManager.attributesOfItem(atPath: segments[0].path)
        metadata.createdAt = (attributes?[.creationDate] as? Date) ?? Date.distantPast
        metadata.durationSeconds = segments.reduce(0) { $0 + (WavFile.duration(of: $1) ?? 0) }
        metadata.state = fileManager.fileExists(atPath: probe.transcriptMarkdown.path) ? .transcribed : .recorded
        return Session(metadata: metadata, folder: folder)
    }

    /// All sessions, newest first.
    public func all() -> [Session] {
        let folders = (try? fileManager.contentsOfDirectory(at: paths.sessions, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return folders.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .compactMap(load(folder:))
            .sorted { $0.metadata.createdAt > $1.metadata.createdAt }
    }

    /// Deletes the WAV files of transcribed sessions older than `days`, keeping transcripts
    /// and metadata. Sessions that were never transcribed keep their audio.
    @discardableResult
    public func deleteAudio(olderThan days: Int, now: Date = Date()) -> [Session] {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var cleaned: [Session] = []
        for var session in all() where session.metadata.state == .transcribed
            && session.metadata.createdAt < cutoff && session.metadata.audioDeleted != true {
            for track in session.metadata.tracks {
                for file in session.segmentFiles(track) { try? fileManager.removeItem(at: file) }
            }
            session.metadata.audioDeleted = true
            try? save(session)
            cleaned.append(session)
        }
        return cleaned
    }

    /// Deletes a whole session folder (audio, transcripts, metadata).
    public func delete(_ session: Session) throws {
        try fileManager.trashItem(at: session.folder, resultingItemURL: nil)
    }

    /// Sessions left in `recording` state by a crash or force quit: repair their WAV
    /// headers so every segment is readable, and mark them `interrupted`.
    @discardableResult
    public func recoverInterrupted(except activeID: String? = nil) -> [Session] {
        var recovered: [Session] = []
        for var session in all() where session.metadata.state == .recording && session.id != activeID {
            var duration = 0.0
            for track in session.metadata.tracks {
                for file in session.segmentFiles(track) {
                    _ = try? WavFile.repairHeader(at: file)
                }
                duration = max(duration, session.segmentFiles(track).reduce(0) { $0 + (WavFile.duration(of: $1) ?? 0) })
            }
            session.metadata.state = .interrupted
            session.metadata.durationSeconds = duration
            session.metadata.endedAt = session.metadata.endedAt
                ?? session.metadata.createdAt.addingTimeInterval(duration)
            try? save(session)
            recovered.append(session)
        }
        return recovered
    }
}
