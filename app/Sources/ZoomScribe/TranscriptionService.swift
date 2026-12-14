import Foundation
import SwiftUI
import Transcription
import ZoomScribeCore

/// Runs transcriptions one at a time in the background and publishes progress.
@MainActor
final class TranscriptionService: ObservableObject {
    struct Job: Identifiable, Equatable {
        let id = UUID()
        let sessionID: String
        let title: String
        let model: WhisperModel
    }

    enum Activity: Equatable {
        case downloading(Double)
        case loadingModel
        case transcribing(Double, String)
    }

    @Published private(set) var queue: [Job] = []
    @Published private(set) var current: Job?
    @Published private(set) var activity: Activity?
    @Published var lastError: String?

    @AppStorage("autoTranscribe") var autoTranscribe = true
    @AppStorage("defaultModel") var defaultModelRaw = WhisperModel.quick.rawValue
    @AppStorage("language") var language = "en"
    @AppStorage("topic") var topic = ""

    let store: SessionStore
    let models = ModelStore()
    var onFinished: ((String) -> Void)?
    private var engines: [WhisperModel: WhisperEngine] = [:]
    private var worker: Task<Void, Never>?
    private var currentTask: Task<Void, Never>?

    init(store: SessionStore) {
        self.store = store
    }

    var defaultModel: WhisperModel { WhisperModel(rawValue: defaultModelRaw) ?? .quick }

    func isQueued(_ sessionID: String) -> Bool {
        current?.sessionID == sessionID || queue.contains { $0.sessionID == sessionID }
    }

    func enqueue(_ session: Session, model: WhisperModel? = nil) {
        guard !isQueued(session.id) else { return }
        var chosen = model ?? defaultModel
        if language != "en" && chosen.isEnglishOnly { chosen = .careful }   // .en models only know English
        queue.append(Job(sessionID: session.id, title: session.metadata.title, model: chosen))
        startWorker()
    }

    /// Cancels only the running job; queued jobs continue.
    func cancelCurrent() {
        currentTask?.cancel()
    }

    func cancelAll() {
        queue.removeAll()
        currentTask?.cancel()
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let job = self.dequeue() {
                // Separate task per job so cancelling one does not cancel the loop.
                let task = Task { await self.run(job) }
                self.currentTask = task
                await task.value
                self.currentTask = nil
            }
            self?.worker = nil
            self?.activity = nil
        }
    }

    private func dequeue() -> Job? {
        guard !queue.isEmpty else { current = nil; return nil }
        current = queue.removeFirst()
        return current
    }

    private func engine(for model: WhisperModel) async throws -> WhisperEngine {
        if let engine = engines[model] { return engine }
        if !models.isDownloaded(model) {
            activity = .downloading(0)
            try await models.download(model) { fraction in
                Task { @MainActor [weak self] in self?.activity = .downloading(fraction) }
            }
        }
        activity = .loadingModel
        let engine = try await WhisperEngine(model: model, store: models)
        engines[model] = engine
        return engine
    }

    private func run(_ job: Job) async {
        guard let session = store.all().first(where: { $0.id == job.sessionID }) else { return }
        do {
            let engine = try await engine(for: job.model)
            try Task.checkCancellation()
            activity = .transcribing(0, "Starting")
            let options = TranscriptionOptions.fromFiles(store.paths, language: language, topic: topic)
            try await SessionTranscriber(engine: engine, store: store).run(session, options: options) { p in
                Task { @MainActor [weak self] in self?.activity = .transcribing(p.fraction, p.detail) }
            }
            onFinished?(job.sessionID)
        } catch is CancellationError {
            lastError = nil
        } catch {
            lastError = "\(job.title): \(error.localizedDescription)"
            onFinished?(job.sessionID)
        }
        current = nil
    }
}
