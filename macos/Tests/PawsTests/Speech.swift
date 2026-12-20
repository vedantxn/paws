import AVFoundation
import Speech

@available(macOS 26, *)
@MainActor func speechReplay(_ data: Data) async throws {
    let ui = Live()
    let browser = FixtureBrowser()
    let session = LiveSession(ui, browser: browser, universal: false)
    defer { session.stop() }
    let t = try await LiveAudio.transcriber()
    let detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
    let analyzer = SpeechAnalyzer(modules: [t, detector])
    try await analyzer.setContext(LiveAudio.context())
    let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t, detector])!
    let raw = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    let converter = AVAudioConverter(from: raw, to: fmt)!
    let (stream, sink) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let tap = MicTap(converter, sink) { level in Task { @MainActor in session.level(level) } }
    try await analyzer.prepareToAnalyze(in: fmt)
    try await analyzer.start(inputSequence: stream)
    let clock = ContinuousClock()
    let start = clock.now
    var first: Duration?
    let activity = Task {
        for try await result in detector.results { session.speech(result.speechDetected) }
    }
    let reader = Task {
        try await LiveAudio.read(t) { text, final, range in
            session.receive(text, final, range: range)
            if first == nil && browser.opened { first = start.duration(to: clock.now) }
        }
    }
    for i in stride(from: 0, to: data.count, by: 3840) {
        let n = min(3840, data.count - i)
        let pcm = AVAudioPCMBuffer(pcmFormat: raw, frameCapacity: 960)!
        pcm.frameLength = AVAudioFrameCount(n / 4)
        data.withUnsafeBytes { bytes in _ = memcpy(pcm.floatChannelData![0], bytes.baseAddress!.advanced(by: i), n) }
        tap.receive(pcm)
        try await clock.sleep(until: start.advanced(by: .milliseconds((i + n) / 96)))
    }
    let duration = start.duration(to: clock.now)
    sink.finish()
    try await analyzer.finalizeAndFinishThroughEndOfInput()
    try await reader.value
    try await activity.value
    try await Task.sleep(for: .milliseconds(1800))
    print("Woof → Apple Speech → simulated browser", first as Any, duration, ui.transcript, browser.actions)
    guard let first, first < duration,
        browser.actions == ["launch", Navigation.searchURL("flights to rome"), "https://example.org/b"]
    else {
        throw LiveError(
            "Speech replay did not reach the expected page. " + ui.events.reversed().joined(separator: "\n"))
    }
}

// Synthetic clips test recognition separately from the session and the browser.
// Rendering to a temporary file keeps the speakers and microphone off.
@available(macOS 26, *)
@MainActor func recognitionTrials() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "Paws-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    var total = 0
    for pass in 0..<5 {
        for task in Scenario.allCases {
            var correct = true
            for (n, line) in task.commands(pass).enumerated() {
                let file = folder.appending(path: "\(task)-\(pass)-\(n).aiff")
                let renderer = Process()
                renderer.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                renderer.arguments = ["-v", "Samantha", "-r", String(140 + 5 * pass), "-o", file.path, line]
                try renderer.run()
                renderer.waitUntilExit()
                let source = try AVAudioFile(forReading: file)
                let t = try await LiveAudio.transcriber()
                let analyzer = SpeechAnalyzer(modules: [t])
                try await analyzer.setContext(LiveAudio.context())
                let reader = Task {
                    var buffer = SpeechBuffer()
                    try await LiveAudio.read(t) { text, final, range in
                        buffer.update(text, final: final, range: range)
                    }
                    return buffer.text
                }
                try await analyzer.start(inputAudioFile: source, finishAfterFile: true)
                let heard = try await reader.value
                if !task.matches(Goal.parse(heard), utterance: n) {
                    print("ASR miss", pass + 1, task.rawValue, heard)
                    correct = false
                }
            }
            if correct { total += 1 }
        }
    }
    print("Synthetic recognition and parsing \(total)/30. No browser actions.")
}

/// Paces rendered speech through the production microphone converter and
/// progressive recognizer. Measures transcript availability before speech
/// ends without opening applications or using the microphone.
@available(macOS 26, *)
@MainActor func streamingRecognitionTrials() async throws {
    let instructions: [(String, [String])] = [
        ("Open Calculator and calculate forty seven plus thirty.", ["open calculator", "plus"]),
        ("Open Numbers and create a worksheet with route in cell A one and distance in cell B one.", ["open numbers", "route", "distance"]),
        ("Search Safari for the James Webb Space Telescope and open the official NASA website.", ["safari", "james webb", "nasa"]),
        ("Open Pages and write a short report about the lowest and highest values in the spreadsheet.", ["open pages", "lowest", "highest", "spreadsheet"]),
        ("Actually change the meeting time to two PM and add the blue folder to the list.", ["actually", "2 pm", "blue folder"]),
        ("Open WhatsApp and find my self chat. Draft a message saying the report is ready for review.", ["whatsapp", "self chat", "report", "review"]),
        ("Wait, change that sentence. Say the meeting will be on Tuesday instead of Monday.", ["wait", "tuesday", "monday"]),
        ("Do not send the message yet. Show me the exact recipient and the revised text.", ["do not send", "recipient", "revised text"]),
    ]
    var passes = 0
    for (index, instruction) in instructions.enumerated() {
        let fileURL = FileManager.default.temporaryDirectory.appending(path: "Paws-stream-check-\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let renderer = Process()
        renderer.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        renderer.arguments = ["-v", "Samantha", "-r", "165", "-o", fileURL.path, instruction.0]
        try renderer.run()
        while renderer.isRunning { try await Task.sleep(for: .milliseconds(40)) }
        guard renderer.terminationStatus == 0 else { throw LiveError("Could not render speech qualification clip.") }
        let source = try AVAudioFile(forReading: fileURL)
        let alternativesEnabled = ProcessInfo.processInfo.environment["PAWS_ASR_ALTERNATIVES"] == "1"
        let module = try await LiveAudio.transcriber(alternatives: alternativesEnabled)
        let analyzer = SpeechAnalyzer(modules: [module])
        try await analyzer.setContext(LiveAudio.context())
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
            let converter = AVAudioConverter(from: source.processingFormat, to: format) else { throw LiveError("No streaming recognition format.") }
        let (stream, sink) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let tap = MicTap(converter, sink, meter: { _ in })
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        let start = Date()
        let reader = Task {
            var transcript = SpeechBuffer()
            var firstPartial: Double?
            var alternatives: [String] = []
            try await LiveAudio.read(module, alternatives: { alternatives += $0.prefix(4) }) { text, final, range in
                transcript.update(text, final: final, range: range)
                if !text.isEmpty, firstPartial == nil { firstPartial = Date().timeIntervalSince(start) }
            }
            return (transcript.text, firstPartial, alternatives)
        }
        let clock = ContinuousClock()
        let began = clock.now
        let chunk = AVAudioFrameCount(source.processingFormat.sampleRate * 0.04)
        while source.framePosition < source.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: chunk) else { throw LiveError("No speech buffer.") }
            try source.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(source.length - source.framePosition)))
            tap.receive(buffer)
            try await clock.sleep(until: began.advanced(by: .seconds(Double(source.framePosition) / source.processingFormat.sampleRate)))
        }
        sink.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let (result, partial, alternatives) = try await reader.value
        let length = Double(source.length) / source.processingFormat.sampleRate
        let normalized = result.cleaned
        let phrases: Bool
        if index == 0 {
            let calculation = normalized.sub(#"^open calculator and "#)
            phrases = normalized.hasPrefix("open calculator ") && KeypadExpression(calculation)?.result == "77"
        } else {
            phrases = instruction.1.allSatisfy { normalized.contains($0) }
        }
        let passed = phrases && (partial.map { $0 < length } ?? false)
        if passed { passes += 1 }
        print("STREAM_ASR \(index+1) passed=\(passed) clip=\(length) first=\(partial ?? -1) transcript=\(result)")
        if alternativesEnabled { print("STREAM_ASR_ALTERNATIVES \(index+1) \(alternatives)") }
        fflush(nil)
    }
    print("STREAM_ASR_SCORE \(passes)/\(instructions.count)")
}
