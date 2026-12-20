import AVFoundation
import ApplicationServices
import Speech

@available(macOS 26, *)
@MainActor func progressiveDesktopCommand(ui: Live, session: LiveSession,
    spoken: String = "Open Finder and open my Downloads folder, actually open my Documents folder, and summarize the visible files and copy that summary into a new TextEdit note.",
    expected: DesktopApp = .finder, offset: Double = 0) async throws -> (Bool, Bool) {
    let audio = FileManager.default.temporaryDirectory.appending(path: "Paws-\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: audio) }
    let renderer = Process()
    renderer.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    renderer.arguments = ["-v", "Samantha", "-r", "150", "-o", audio.path, spoken]
    try renderer.run()
    while renderer.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    guard renderer.terminationStatus == 0 else { throw LiveError("Could not render progressive speech trial") }
    let file = try AVAudioFile(forReading: audio)
    let transcriber = try await LiveAudio.transcriber()
    let detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
    let modules: [any SpeechModule] = [transcriber, detector]
    let analyzer = SpeechAnalyzer(modules: modules)
    try await analyzer.setContext(LiveAudio.context())
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules),
        let converter = AVAudioConverter(from: file.processingFormat, to: format) else {
        throw LiveError("No format for streaming speech trial")
    }
    let (stream, sink) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let tap = MicTap(converter, sink) { level in Task { @MainActor in session.level(level) } }
    try await analyzer.prepareToAnalyze(in: format)
    try await analyzer.start(inputSequence: stream)
    let reader = Task {
        try await LiveAudio.read(transcriber) { text, final, range in
            session.receive(text, final, range: (range.lowerBound + offset)..<(range.upperBound + offset))
        }
    }
    let activity = Task {
        for try await result in detector.results { session.speech(result.speechDetected) }
    }
    let start = ContinuousClock.now
    var first: Duration?
    var selectedDocuments = false
    var openedDownloads = false
    func observe() {
        guard let target = session.desktop.target, target.app == expected else { return }
        if first == nil { first = start.duration(to: .now) }
        let folder = DesktopAX.url(target.ax)?.lastPathComponent ?? (axValue(target.ax, "AXTitle") as? String ?? "")
        if folder == "Documents" { selectedDocuments = true }
        if folder == "Downloads" { openedDownloads = true }
    }
    let chunk = AVAudioFrameCount(file.processingFormat.sampleRate * 0.04)
    while file.framePosition < file.length {
        guard ui.active, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
            throw LiveError("Progressive test stopped")
        }
        try file.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(file.length - file.framePosition)))
        tap.receive(buffer)
        try await ContinuousClock().sleep(until: start.advanced(by: .seconds(Double(file.framePosition) / file.processingFormat.sampleRate)))
        observe()
    }
    let duration = start.duration(to: .now)
    sink.finish()
    try await analyzer.finalizeAndFinishThroughEndOfInput()
    try await reader.value
    try await activity.value
    let deadline = ContinuousClock.now + .seconds(30)
    while session.working && .now < deadline {
        observe()
        try await Task.sleep(for: .milliseconds(100))
    }
    observe()
    let final = try? await session.desktop.snapshot()
    let copied = final?.target.app == .textedit && !ui.answer.isEmpty && (final?.nodes.contains {
        $0.role == "AXTextArea" && axValue($0.ax, "AXValue") as? String == ui.answer
    } ?? false)
    // The starting Finder window may already have Downloads selected. The
    // completed-folder event is the evidence of a dispatched folder action.
    Integration.log("PROGRESSIVE CLIP · \(duration)")
    Integration.log("First \(expected.name) observation · \(first.map(String.init(describing:)) ?? "none")")
    Integration.log("Opened before speech ended · \(first.map { $0 < duration } ?? false)")
    Integration.log("Observed Documents · \(selectedDocuments) · observed Downloads · \(openedDownloads)")
    Integration.log("Exact summary copied · \(copied) · status \(ui.status) · result \(ui.completed)")
    Integration.log("Final recognized instruction · \(ui.transcript)")
    return (first.map { $0 < duration } ?? false, copied)
}

@available(macOS 26, *)
@MainActor func prerecordedCommand(_ text: String) async throws -> String {
    let audio = FileManager.default.temporaryDirectory.appending(path: "Paws-\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: audio) }
    let renderer = Process()
    renderer.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    renderer.arguments = ["-v", "Samantha", "-r", "150", "-o", audio.path, text]
    try renderer.run()
    while renderer.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    guard renderer.terminationStatus == 0 else { throw LiveError("Couldn’t generate the test audio.") }
    let file = try AVAudioFile(forReading: audio)
    let module = try await LiveAudio.transcriber()
    let analyzer = SpeechAnalyzer(modules: [module])
    try await analyzer.setContext(LiveAudio.context())
    let reader = Task {
        var buffer = SpeechBuffer()
        try await LiveAudio.read(module) { text, final, range in
            buffer.update(text, final: final, range: range)
        }
        return buffer.text
    }
    do {
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await reader.value
    } catch {
        reader.cancel()
        await analyzer.cancelAndFinishNow()
        throw error
    }
}

/// Stream a rendered utterance through the same progressive ASR event path as
/// the microphone, paced by audio timestamps. No command text is injected.
@available(macOS 26, *)
@MainActor func streamAgentUtterance(_ words: String, session: LiveSession, offset: Double) async throws -> Double {
    let audio = FileManager.default.temporaryDirectory.appending(path: "Paws-stream-\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: audio) }
    let renderer = Process()
    renderer.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    renderer.arguments = ["-v", "Samantha", "-r", "150", "-o", audio.path, words]
    try renderer.run()
    while renderer.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    guard renderer.terminationStatus == 0 else { throw LiveError("Cannot render benchmark speech.") }
    let file = try AVAudioFile(forReading: audio)
    let module = try await LiveAudio.transcriber(alternatives: true)
    let analyzer = SpeechAnalyzer(modules: [module])
    try await analyzer.setContext(LiveAudio.context())
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
        let converter = AVAudioConverter(from: file.processingFormat, to: format) else { throw LiveError("No streaming audio format.") }
    let (stream, sink) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let tap = MicTap(converter, sink) { level in Task { @MainActor in session.level(level) } }
    try await analyzer.prepareToAnalyze(in: format)
    try await analyzer.start(inputSequence: stream)
    let reader = Task {
        try await LiveAudio.read(module, alternatives: { session.receiveAlternatives($0) }) { text, final, range in
            session.receive(text, final, range: (range.lowerBound + offset)..<(range.upperBound + offset))
        }
    }
    let start = ContinuousClock.now
    let chunk = AVAudioFrameCount(file.processingFormat.sampleRate * 0.04)
    session.speech(true)
    do {
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { throw LiveError("Cannot allocate speech buffer.") }
            try file.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(file.length - file.framePosition)))
            tap.receive(buffer)
            try await ContinuousClock().sleep(until: start.advanced(by: .seconds(Double(file.framePosition) / file.processingFormat.sampleRate)))
        }
        session.speech(false)
        sink.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await reader.value
    } catch {
        session.speech(false)
        sink.finish()
        reader.cancel()
        await analyzer.cancelAndFinishNow()
        throw error
    }
    return Double(file.length) / file.processingFormat.sampleRate
}
