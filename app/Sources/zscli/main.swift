// zscli: command-line front end to the app's transcription code, for testing and scripting.
//   swift run zscli transcribe <session folder> [--careful] [--topic "..."] [--language en]
//   swift run zscli download [--careful]

import Foundation
import Transcription
import ZoomScribeCore

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    fail("usage: zscli transcribe <session folder> [--careful] [--topic TEXT] [--language CODE]\n       zscli download [--careful]")
}
args.removeFirst()

var model = WhisperModel.quick
var topic = ""
var language = "en"
var target: String?
var i = 0
while i < args.count {
    switch args[i] {
    case "--careful": model = .careful
    case "--topic": i += 1; topic = i < args.count ? args[i] : ""
    case "--language": i += 1; language = i < args.count ? args[i] : "en"
    default: target = args[i]
    }
    i += 1
}

let paths = ZoomScribePaths()
let store = SessionStore(paths: paths)
let models = ModelStore()

switch command {
case "download":
    let start = Date()
    let name = model.rawValue
    let url = try await models.download(model) { fraction in
        FileHandle.standardError.write(Data(String(format: "\rDownloading %@ %3.0f%%", name, fraction * 100).utf8))
    }
    print("\nDownloaded to \(url.path) in \(Int(Date().timeIntervalSince(start))) s")

case "transcribe":
    guard let target else { fail("transcribe needs a session folder") }
    let folder = URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
    guard let session = store.load(folder: folder) else { fail("No session or seg_*.wav files in \(folder.path)") }
    let t0 = Date()
    FileHandle.standardError.write(Data("Loading \(model.rawValue)\(models.isDownloaded(model) ? "" : " (downloading first)") ...\n".utf8))
    let engine = try await WhisperEngine(model: model, store: models)
    let loaded = Date()
    let transcriber = SessionTranscriber(engine: engine, store: store)
    let options = TranscriptionOptions.fromFiles(paths, language: language, topic: topic)
    let transcript = try await transcriber.run(session, options: options) { p in
        FileHandle.standardError.write(Data(String(format: "\r%3.0f%% %@          ", p.fraction * 100, p.detail).utf8))
    }
    let audio = session.metadata.tracks.flatMap { session.segmentFiles($0) }.compactMap(WavFile.duration).reduce(0, +)
    print(String(format: "\nModel load %.1f s, transcription %.1f s for %.1f s of audio, %d segments.",
                 loaded.timeIntervalSince(t0), Date().timeIntervalSince(loaded), audio, transcript.segments.count))
    print("Wrote \(session.transcriptMarkdown.path)")

default:
    fail("unknown command \(command)")
}
