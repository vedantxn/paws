// Standalone benchmark for FluidAudio. Build against the separately cloned
// FluidAudio package; this file is outside the Paws production target.
import AVFoundation
import CoreML
import FluidAudio
import Foundation

private struct Clip: Decodable {
    let id: Int
    let path: String
    let text: String
    let required: [String]
}

private struct Result: Encodable {
    let id: Int
    let transcript: String
    let audioSeconds: Double
    let firstPartialSeconds: Double?
    let finalizeSeconds: Double
    let passed: Bool
}

@main struct Probe {
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            throw NSError(domain: "Pass the clip manifest and model directory.", code: 1)
        }
        let clips = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let modelsDirectory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let repo = Repo.parakeetEou160
        let modelDirectory = modelsDirectory.appendingPathComponent(repo.folderName)
        if !FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("streaming_encoder.mlmodelc").path) {
            try await ModelHub.download(repo, to: modelsDirectory)
        }
        let modelConfiguration = MLModelConfiguration()
        modelConfiguration.computeUnits = .all
        let manager = StreamingEouAsrManager(configuration: modelConfiguration, chunkSize: .ms160)
        try await manager.loadModels(from: modelDirectory)
        for clip in clips {
            await manager.reset()
            let audio = try AVAudioFile(forReading: URL(fileURLWithPath: clip.path))
            let chunkFrames = AVAudioFrameCount(audio.processingFormat.sampleRate * 0.04)
            let clock = ContinuousClock()
            let began = clock.now
            let start = Date()
            var first: Double?
            while audio.framePosition < audio.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: chunkFrames) else {
                    throw NSError(domain: "Audio buffer allocation failed", code: 2)
                }
                try audio.read(into: buffer, frameCount: min(chunkFrames, AVAudioFrameCount(audio.length - audio.framePosition)))
                _ = try await manager.process(audioBuffer: buffer)
                if first == nil, !(await manager.getPartialTranscript()).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    first = Date().timeIntervalSince(start)
                }
                try await clock.sleep(until: began.advanced(by: .seconds(Double(audio.framePosition) / audio.processingFormat.sampleRate)))
            }
            let finalize = Date()
            let transcript = try await manager.finish()
            let normalized = transcript.lowercased().replacingOccurrences(of: "[,!?;:.]+", with: " ", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let duration = Double(audio.length) / audio.processingFormat.sampleRate
            let contentMatches = clip.id == 1
                ? normalized.contains("open calculator") && (normalized.contains("47+30") || normalized.contains("47 plus 30") || normalized.contains("47 + 30") || normalized.contains("forty seven plus thirty"))
                : clip.required.allSatisfy { normalized.contains($0) }
            let result = Result(id: clip.id, transcript: transcript, audioSeconds: duration, firstPartialSeconds: first,
                finalizeSeconds: Date().timeIntervalSince(finalize), passed: contentMatches && (first.map { $0 < duration } ?? false))
            print("PARAKEET_ASR " + String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        }
        await manager.cleanup()
    }
}
