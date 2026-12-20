import AVFoundation
import Accelerate
import Speech

// The tap owns this converter. Never await model, UI or playback work from it.
@available(macOS 26, *)
final class MicTap: @unchecked Sendable {
    let converter: AVAudioConverter
    let output: AsyncStream<AnalyzerInput>.Continuation
    let meter: @Sendable (Float) -> Void
    init(
        _ converter: AVAudioConverter, _ output: AsyncStream<AnalyzerInput>.Continuation,
        meter: @escaping @Sendable (Float) -> Void
    ) {
        self.converter = converter
        self.output = output
        self.meter = meter
    }
    // AVAudioConverter pulls synchronously for the duration of convert().
    private final class Pull: @unchecked Sendable {
        var input: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { input = buffer }
    }
    func receive(_ input: AVAudioPCMBuffer) {
        if let samples = input.floatChannelData?[0], input.frameLength > 0 {
            var rms: Float = 0
            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(input.frameLength))
            meter(rms)
        }
        let fmt = converter.outputFormat
        let n = ceil(Double(input.frameLength) * fmt.sampleRate / input.format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n) + 32) else { return }
        let pull = Pull(input)
        let status = converter.convert(to: buffer, error: nil) { _, flag in
            guard let next = pull.input else {
                flag.pointee = .noDataNow
                return nil
            }
            pull.input = nil
            flag.pointee = .haveData
            return next
        }
        if status != .error && buffer.frameLength > 0 { output.yield(AnalyzerInput(buffer: buffer)) }
    }
}

@available(macOS 26, *)
@MainActor final class LiveAudio {
    private var engine: AVAudioEngine?
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var output: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<Void, Never>?
    private var activity: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var deviceChanges: NSObjectProtocol?
    private var recovery: Task<Void, Never>?
    private var generation = 0
    private(set) var voiceEnabled = false
    var speaking = false
    var onText: (String, Bool, Range<Double>) -> Void = { _, _, _ in }
    var onAlternatives: ([String]) -> Void = { _ in }
    var onSpeech: (Bool) -> Void = { _ in }
    var onLevel: (Float) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    var onNotice: (String) -> Void = { _ in }

    static func transcriber(alternatives: Bool = false) async throws -> any SpeechModule {
        let preferred = ["en_IN", "en_US"]
        let transcription = await SpeechTranscriber.installedLocales
        if let locale = preferred.compactMap({ id in transcription.first { $0.identifier == id } }).first {
            var preset = SpeechTranscriber.Preset.progressiveTranscription
            if alternatives {
                preset.reportingOptions.insert(.alternativeTranscriptions)
                preset.attributeOptions.insert(.transcriptionConfidence)
            }
            return SpeechTranscriber(locale: locale, preset: preset)
        }
        let installed = await DictationTranscriber.installedLocales
        guard let locale = preferred.compactMap({ id in installed.first { $0.identifier == id } }).first else {
            throw LiveError("Install English dictation in System Settings → Keyboard.")
        }
        var preset = DictationTranscriber.Preset.progressiveLongDictation
        preset.reportingOptions.insert(.frequentFinalization)
        if alternatives {
            preset.reportingOptions.insert(.alternativeTranscriptions)
            preset.attributeOptions.insert(.transcriptionConfidence)
        }
        return DictationTranscriber(locale: locale, preset: preset)
    }
    static func read(_ module: any SpeechModule, alternatives: (([String]) -> Void)? = nil, emit: (String, Bool, Range<Double>) -> Void) async throws {
        func deliver(_ text: AttributedString, _ result: any SpeechModuleResult) throws {
            try Task.checkCancellation()
            let start = result.range.start.seconds, end = result.range.end.seconds
            guard start.isFinite, end.isFinite, end >= start else { return }
            emit(String(text.characters), result.isFinal, start..<end)
        }
        if let module = module as? SpeechTranscriber {
            for try await r in module.results {
                if r.isFinal { alternatives?(r.alternatives.map { String($0.characters) }) }
                try deliver(r.text, r)
            }
        } else if let module = module as? DictationTranscriber {
            for try await r in module.results {
                if r.isFinal { alternatives?(r.alternatives.map { String($0.characters) }) }
                try deliver(r.text, r)
            }
        }
    }
    static func context() -> AnalysisContext {
        let ctx = AnalysisContext()
        let installedNames = DesktopApp.allCases.map(\.name).filter { !$0.isEmpty }.prefix(100)
        ctx.contextualStrings[.general] = [
            "Chrome", "Google Chrome", "GitHub", "README", "repository", "Homebrew", "Wikipedia", "Paws",
            "scroll down", "scroll up", "open the second result", "open the first result", "go back",
            "llama.cpp", "Mac install instructions", "GitHub repository", "wait", "hold on", "pause", "continue",
            "WhatsApp", "Safari", "Gmail", "Finder", "TextEdit", "my self chat", "draft a reply", "revise the draft",
            "send it", "cancel send", "create a new note",
            "Numbers", "Pages", "Excel", "spreadsheet", "worksheet", "cell", "planet", "orbital period", "Earth days",
            "set cell A1", "set cell B1", "add the result to cell A2", "create a report in Pages",
        ] + ["A","B","C","D","E","F","G"].flatMap { column in
            (1...12).flatMap { ["cell \(column)\($0)", "column \(column) row \($0)"] }
        } + installedNames.flatMap { [$0, "open \($0)"] }
        return ctx
    }
    func start() async throws {
        let t = try await Self.transcriber(alternatives: true)
        onNotice(t is SpeechTranscriber ? "On-device speech transcription" : "On-device dictation")
        let detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
        let modules: [any SpeechModule] = [t, detector]
        let analyzer = SpeechAnalyzer(modules: modules)
        self.analyzer = analyzer
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw LiveError("No dictation audio format available.")
        }
        try await analyzer.setContext(Self.context())
        try await analyzer.prepareToAnalyze(in: fmt)
        try Task.checkCancellation()
        let (inputs, sink) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(100))
        output = sink
        try await analyzer.start(inputSequence: inputs)
        try Task.checkCancellation()
        reader = Task { [weak self] in
            do {
                try await Self.read(t, alternatives: { self?.onAlternatives($0) }) { text, final, range in
                    self?.onText(text, final, range)
                }
                if !Task.isCancelled { self?.onFailure("Dictation ended. Restart Live.") }
            } catch { if !Task.isCancelled { self?.onFailure(error.localizedDescription) } }
        }
        activity = Task { [weak self] in
            do {
                for try await result in detector.results {
                    try Task.checkCancellation()
                    self?.onSpeech(result.speechDetected)
                }
            } catch {
                if !Task.isCancelled { self?.onNotice("Using microphone levels for speech detection.") }
            }
        }
        if UserDefaults.standard.bool(forKey: "PawsAcousticTest") {
            // A speaker-to-microphone replay needs to be audible to the mic.
            engine = try startEngine(format: fmt, sink: sink, voiceProcessing: false)
        } else {
            do {
                engine = try startEngine(format: fmt, sink: sink, voiceProcessing: true)
                voiceEnabled = true
            } catch {
                engine = try startEngine(format: fmt, sink: sink, voiceProcessing: false)
            }
        }
        // Core Audio can reconfigure its voice processing device shortly after
        // start. Verify the engine survived before reporting that Live is ready.
        try await Task.sleep(for: .milliseconds(480))
        if engine?.isRunning != true {
            try restartMicrophone(format: fmt, sink: sink)
        }
        deviceChanges = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let changedEngine = note.object as? AVAudioEngine else { return }
            let identifier = ObjectIdentifier(changedEngine)
            MainActor.assumeIsolated {
                guard let self, let engine = self.engine, ObjectIdentifier(engine) == identifier else { return }
                self.recovery?.cancel()
                self.recovery = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(280))
                        guard let self, self.engine?.isRunning == false else { return }
                        try self.restartMicrophone(format: fmt, sink: sink)
                        self.onNotice("Audio device changed. Microphone restarted with captions.")
                    } catch is CancellationError {
                    } catch {
                        self?.onFailure(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func restartMicrophone(
        format: AVAudioFormat, sink: AsyncStream<AnalyzerInput>.Continuation
    ) throws {
        stopEngine()
        engine = try startEngine(format: format, sink: sink, voiceProcessing: false)
    }

    private func startEngine(
        format dictationFormat: AVAudioFormat,
        sink: AsyncStream<AnalyzerInput>.Continuation,
        voiceProcessing: Bool
    ) throws -> AVAudioEngine {
        let candidate = AVAudioEngine()
        let node = candidate.inputNode
        if voiceProcessing { try node.setVoiceProcessingEnabled(true) }
        let raw = node.outputFormat(forBus: 0)
        guard raw.sampleRate > 0, raw.channelCount > 0,
            let converter = AVAudioConverter(from: raw, to: dictationFormat)
        else {
            throw LiveError("Select an available microphone.")
        }
        if voiceProcessing {
            let outputNode = candidate.outputNode
            let channels = outputNode.inputFormat(forBus: 0).channelCount
            guard channels > 0,
                let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: raw.sampleRate, channels: channels)
            else { throw LiveError("Select an available audio output.") }
            let mixer = candidate.mainMixerNode
            // The voice-processing unit requires matching input and output rates.
            // The mixer resamples Woof's 24 kHz PCM to the I/O rate.
            candidate.connect(mixer, to: outputNode, format: playbackFormat)
            candidate.attach(player)
            candidate.connect(player, to: mixer, format: format)
        }
        let tap = MicTap(converter, sink) { [weak self] level in
            Task { @MainActor in self?.onLevel(level) }
        }
        node.installTap(onBus: 0, bufferSize: 1024, format: raw) { @Sendable buffer, _ in tap.receive(buffer) }
        do {
            try candidate.start()
            return candidate
        } catch {
            node.removeTap(onBus: 0)
            candidate.stop()
            if voiceProcessing { candidate.detach(player) }
            throw error
        }
    }

    func play(_ data: Data) {
        let n = AVAudioFrameCount(data.count / 4)
        guard voiceEnabled, engine?.isRunning == true, n > 0,
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n),
            let samples = pcm.floatChannelData?[0]
        else { return }
        pcm.frameLength = n
        data.withUnsafeBytes { _ = memcpy(samples, $0.baseAddress!, Int(n) * 4) }
        hush()
        let id = generation
        speaking = true
        player.scheduleBuffer(pcm, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in if self?.generation == id { self?.speaking = false } }
        }
        player.play()
    }
    func hush() {
        generation += 1
        if speaking { player.stop() }
        speaking = false
    }
    private func stopEngine() {
        hush()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            if voiceEnabled { engine.detach(player) }
        }
        engine = nil
        voiceEnabled = false
    }
    func stop() {
        if let deviceChanges { NotificationCenter.default.removeObserver(deviceChanges) }
        deviceChanges = nil
        recovery?.cancel()
        recovery = nil
        stopEngine()
        reader?.cancel()
        reader = nil
        activity?.cancel()
        activity = nil
        output?.finish()
        output = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }
}
