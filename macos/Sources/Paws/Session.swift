import AVFoundation
import AppKit
import Carbon

private final class LiveWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class Live: ObservableObject {
    static let shared = Live()
    @Published var active = false
    @Published var busy = false
    @Published var failure = ""
    @Published var status = "Getting ready…"
    @Published var transcript = ""
    @Published var completed = ""
    @Published var activeApp = ""
    @Published var answer = ""
    @Published var sendReview: DeliveryReview? { didSet { resize() } }
    @Published var events = [String]()
    @Published var paused = false
    @Published var listening = false
    @Published var microphoneStarting = false
    @Published var screenAccess = false
    @Published var accessibilityNeeded = false
    @Published var amplitude: Float = 0
    @Published var shortcut = false
    @Published var expanded = false { didSet { resize() } }
    private var session: AnyObject?
    #if LIVE_TRIAL
    @available(macOS 26, *) var trialSession: LiveSession? { session as? LiveSession }
    var trialInputLabel: String?
    @available(macOS 26, *)
    func showTrial(_ trial: LiveSession, inputLabel: String) {
        session = trial
        trialInputLabel = inputLabel
        active = true
        listening = false
        screenAccess = CGPreflightScreenCaptureAccess()
        status = "Starting test…"
        showPanel()
        monitor()
    }
    #endif
    private var panel: NSPanel?
    private var hotkey: EventHotKeyRef?
    private var shutdown: NSObjectProtocol?
    private var global: Any?, local: Any?
    private var lastEscape = Date.distantPast
    private var start = Date()

    func install() {
        guard shutdown == nil else { return }
        shutdown = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Live.shared.stop() }
        }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                Task { @MainActor in Live.shared.toggle() }
                return noErr
            }, 1, &type, nil, nil)
        shortcut =
            RegisterEventHotKey(
                UInt32(kVK_Space), UInt32(optionKey), EventHotKeyID(signature: 0x5041_5753, id: 1),
                GetApplicationEventTarget(), 0, &hotkey) == noErr
    }
    func log(_ message: String) {
        let entry = String(format: "%6.2fs  ", Date().timeIntervalSince(start)) + message
        events.insert(entry, at: 0)
        if events.count > 100 { events.removeLast() }
        #if LIVE_TRIAL
        if (CommandLine.arguments.contains("--research-long") || CommandLine.arguments.contains("--universal-benchmark")), message != "Command updated", message != "Queued follow-up" {
            Integration.log("ACTION \(entry)")
        }
        #endif
    }
    func toggle(openGmail: Bool = false, textOnly: Bool = false, universal: Bool = true) {
        if active {
            stop()
            return
        }
        guard !busy else { return }
        guard #available(macOS 26, *) else {
            failure = "Live requires macOS 26."
            return
        }
        start = Date()
        failure = ""
        status = textOnly ? "Starting Live…" : "Preparing microphone…"
        events = []
        paused = false
        active = true
        transcript = ""
        completed = ""
        expanded = false
        screenAccess = CGPreflightScreenCaptureAccess()
        accessibilityNeeded = !AXIsProcessTrusted()
        let s = LiveSession(self, universal: universal)
        session = s
        showPanel()
        s.start(openGmail: openGmail, textOnly: textOnly)
    }
    func submit(_ text: String) {
        if #available(macOS 26, *) { (session as? LiveSession)?.submit(text) }
    }
    func toggleMicrophone() {
        if #available(macOS 26, *) { (session as? LiveSession)?.toggleMicrophone() }
    }
    func confirmSend(_ id: UUID) {
        if #available(macOS 26, *) { (session as? LiveSession)?.confirmSend(id) }
    }
    func cancelSend() {
        if #available(macOS 26, *) { (session as? LiveSession)?.cancelSend() }
    }
    func requestScreenAccess() {
        screenAccess = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        if screenAccess {
            log("Screen recording enabled. Open the target app again to enable vision.")
        } else {
            log("Enable Paws in Privacy & Security → Screen & System Audio Recording, then reopen Paws.")
            if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(settings)
            }
        }
    }
    func openAccessibilitySettings() {
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }
    func monitor() {
        global = NSEvent.addGlobalMonitorForEvents(matching: [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.input(event) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window !== self?.panel || event.keyCode == kVK_Escape { self?.input(event) }
            }
            return event
        }
    }
    private func input(_ event: NSEvent) {
        if SyntheticInputLedger.shared.isSynthetic(event) { return }
        if event.type == .keyDown && event.keyCode == kVK_Escape {
            if !event.isARepeat && Date().timeIntervalSince(lastEscape) < 1 {
                stop()
                return
            }
            lastEscape = Date()
        }
        if #available(macOS 26, *), let s = session as? LiveSession, !paused,
            s.working || sendReview != nil,
            s.desktopHasFocus || s.mail.isUserInteraction(event) || (s.chrome as? Chrome)?.isUserInteraction(event) == true || s.working
        {
            log("Manual interaction in the controlled app · \(event.type == .keyDown ? "keyboard" : "pointer")")
            s.pause()
        }
    }
    func pauseOrResume() {
        if #available(macOS 26, *), let s = session as? LiveSession {
            if paused { s.resume() } else { s.pause() }
        }
    }
    func stop(_ problem: String = "") {
        if #available(macOS 26, *) { (session as? LiveSession)?.stop() }
        session = nil
        active = false
        listening = false
        microphoneStarting = false
        paused = false
        amplitude = 0
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        lastEscape = .distantPast
        panel?.orderOut(nil)
        panel = nil
        transcript = ""
        completed = ""
        activeApp = ""
        answer = ""
        sendReview = nil
        events = []
        status = ""
        failure = problem
        if !problem.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true })?.makeKeyAndOrderFront(
                nil)
        }
    }

    func resize() {
        guard let panel else { return }
        let h: CGFloat = sendReview != nil ? 340 : expanded ? 330 : 88
        panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.maxY - h, width: 458, height: h), display: true)
    }
    func avoidOverlay(around axRect: CGRect) {
        guard let panel, let primary = NSScreen.screens.first, let screen = panel.screen ?? NSScreen.main else { return }
        let target = CGRect(x: axRect.minX, y: primary.frame.maxY - axRect.maxY, width: axRect.width, height: axRect.height)
        guard panel.frame.intersects(target) else { return }
        let area = screen.visibleFrame, size = panel.frame.size
        let points = [CGPoint(x: area.minX + 16, y: area.maxY - size.height - 16),
            CGPoint(x: area.maxX - size.width - 16, y: area.maxY - size.height - 16),
            CGPoint(x: area.minX + 16, y: area.minY + 16),
            CGPoint(x: area.maxX - size.width - 16, y: area.minY + 16)]
        if let point = points.first(where: { !CGRect(origin: $0, size: size).intersects(target) }) {
            panel.setFrame(CGRect(origin: point, size: size), display: true)
        }
    }
    private func showPanel() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let panel = LiveWindow(
            contentRect: NSRect(x: screen.midX - 229, y: screen.maxY - 104, width: 458, height: 88),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = makeLiveView(self)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

@available(macOS 26, *)
@MainActor final class LiveSession {
    unowned let ui: Live
    let chrome: any Browsing
    let mail = SafariMail()
    let desktop = DesktopSurface()
    lazy var whatsapp = WhatsAppControl(surface: desktop)
    private var desktopGoal: DesktopGoal?
    private var finishedDesktop: [DesktopInstruction] = []
    private var lastDesktopText: String?
    private var lastSummary: String?
    private var lastDraft: String?
    private lazy var controller = DesktopController(desktop)
    private lazy var office = OfficeControl(desktop)
    private var researchNotes: [String] = []
    private var lastResearchEvidence = ""
    private var worksheetText = ""
    private var reportText: String?
    #if LIVE_TRIAL
    var trialWorksheet: String { worksheetText }
    func adoptResearchTestGrid() async throws { worksheetText = try await office.adoptResearchTestGrid() }
    var trialReport: String? { reportText }
    func resetUniversalTrial() async {
        agentPreview?.cancel()
        agentPreview = nil
        previewApp = nil
        utteranceCommit?.cancel()
        utteranceCommit = nil
        utteranceFinals = []
        segmentAlternatives = []
        utteranceAlternatives = []
        provisionalSpeech = ""
        let previous = work
        cancel()
        await previous?.value
        desktop.clear()
        agentMemory = AgentMemory()
        creationBaseline = desktop.creationGeneration
        authorizedWhatsAppRecipient = nil
        agent = UniversalController(desktop)
        desktopGoal = nil
        finishedDesktop = []
        goal = Goal()
        done = []
        buffer = SpeechBuffer()
        baseline = ""
        lastHeard = ""
        ui.paused = false
        ui.completed = ""
        ui.answer = ""
        firstAgentInput = nil
        firstAgentDispatch = nil
        agentDispatches = 0
    }
    var trialFirstActionSeconds: Double? {
        guard let firstAgentInput, let firstAgentDispatch else { return nil }
        return firstAgentDispatch.timeIntervalSince(firstAgentInput)
    }
    var trialActionCount: Int { agentDispatches }
    var trialHasPendingInput: Bool {
        !utteranceFinals.isEmpty || utteranceCommit != nil || !agentMemory.queued.isEmpty
    }
    #endif
    private var speechPrefix: [DesktopInstruction] = []
    private var desktopReplyContext = false
    private var reviewDeadline: Task<Void, Never>?
    private var sending = false
    private var dispatched = false
    private var interruptedDesktopStep = false
    private var mailCommand: MailCommand?
    private var writtenDraft: (address: GmailAddress, text: String)?
    private let audio = LiveAudio(), voice = Voice()
    private let brain: Brain
    private let universalMode: Bool
    private lazy var agent = UniversalController(desktop)
    private var agentMemory = AgentMemory()
    private var creationBaseline = 0
    private var authorizedWhatsAppRecipient: String?
    private var groundingBrain: Brain?
    private var groundingIdle: Task<Void, Never>?
    private var agentBarrier: Task<Void, Never>?
    private var agentPreview: Task<Void, Never>?
    private var previewApp: DesktopApp?
    private var provisionalSpeech = ""
    private var utteranceFinals: [String] = []
    private var segmentAlternatives: [String] = []
    private var utteranceAlternatives: [String] = []
    private var utteranceCommit: Task<Void, Never>?
    private var firstAgentInput: Date?
    private var firstAgentDispatch: Date?
    private var agentDispatches = 0
    private var microphone: Task<Void, Never>?, warm: Task<Void, Never>?, work: Task<Void, Never>?,
        reply: Task<Void, Never>?
    private var buffer = SpeechBuffer()
    private var goal = Goal(), previous = Goal()
    private var done: [Move] = []
    private var revision = Revision()
    private var lastVoice = Date.distantPast, lastText = Date.distantPast
    private var lastHeard = "", baseline = ""
    private var stopped = false
    private var fresh = true
    private var lastSearch: String?
    private var history = [String]()
    private var pending: (step: Move, from: String, host: String?)?
    private var speechActive = false
    private var noiseFloor: Float = 0.002
    var working: Bool { work != nil }
    var desktopHasFocus: Bool {
        desktop.target?.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier && desktop.target != nil
    }
    #if LIVE_TRIAL
    func rebindTrialDraft(expected body: String) throws {
        writtenDraft = (try mail.rebindTrialDraft(expected: body), body)
    }
    func adoptWhatsAppTestDraft(_ chat: WhatsAppConversation) throws {
        try whatsapp.adoptSelfChatTestDraft(chat)
        desktopReplyContext = true
    }
    #endif

    init(_ owner: Live, browser: any Browsing = Chrome(), brain: Brain = Brain(), universal: Bool = true) {
        ui = owner
        chrome = browser
        self.brain = brain
        self.universalMode = universal
        desktop.onTargetRect = { [weak owner] rect in owner?.avoidOverlay(around: rect) }
        desktop.onDispatch = { [weak self] in
            guard let self else { return }
            dispatched = true
            if universalMode {
                agentDispatches += 1
                if firstAgentDispatch == nil { firstAgentDispatch = Date() }
            }
        }
        desktop.onInvalidated = { [weak self] in
            guard let self, working || ui.sendReview != nil else { return }
            let foreground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
            ui.log("Desktop observation interrupted · expected \(desktop.target?.app.bundle ?? "none") · foreground \(foreground)")
            let sent = sending && dispatched
            pause()
            if !sent { ui.status = "App focus changed · return to continue" }
        }
    }
    func start(openGmail: Bool = false, textOnly: Bool = false) {
        chrome.onMessage = { [weak self] in self?.ui.log($0) }
        voice.status = { [weak self] in self?.ui.log($0) }
        voice.playback = { [weak self] pcm in
            guard let self, !stopped, !ui.paused, ui.listening, Date().timeIntervalSince(lastVoice) > 0.24 else { return }
            audio.play(pcm)
        }
        audio.onText = { [weak self] text, final, range in self?.receive(text, final, range: range) }
        audio.onAlternatives = { [weak self] options in self?.receiveAlternatives(options) }
        audio.onSpeech = { [weak self] active in self?.speech(active) }
        audio.onLevel = { [weak self] value in self?.level(value) }
        audio.onFailure = { [weak self] error in if let self, !stopped { stopMicrophone(error) } }
        audio.onNotice = { [weak self] value in self?.ui.log(value) }
        ui.monitor()
        warm = Task { [weak self] in
            guard let self else { return }
            do {
                try await brain.startConfigured()
                ui.log("Local action model ready")
            } catch { if !stopped { ui.log(error.localizedDescription) } }
        }
        ui.status = "Listening"
        if !textOnly { toggleMicrophone() }
        else { ui.log("Typed input ready") }
        if universalMode {
            if openGmail { submit("Open my Gmail in Safari.") }
        } else if openGmail {
            mailCommand = .check
            scheduleMail()
        }
    }

    func toggleMicrophone() {
        guard !stopped, !ui.microphoneStarting else { return }
        if ui.listening { stopMicrophone(); return }
        ui.microphoneStarting = true
        buffer = SpeechBuffer()
        baseline = ""
        fresh = true
        lastHeard = ""
        microphone = Task { [weak self] in
            guard let self else { return }
            defer { ui.microphoneStarting = false }
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw LiveError("Allow Paws in Privacy & Security → Microphone.")
                }
                try Task.checkCancellation()
                try await audio.start()
                try Task.checkCancellation()
                if audio.voiceEnabled {
                    do { try voice.start() } catch { ui.log("Voice unavailable · \(error.localizedDescription)") }
                } else {
                    ui.log("Echo cancellation unavailable. Using captions.")
                }
                ui.listening = true
                ui.log("Microphone ready · English")
            } catch { if !stopped && !Task.isCancelled { stopMicrophone(error.localizedDescription) } }
        }
    }

    private func stopMicrophone(_ issue: String? = nil) {
        microphone?.cancel()
        audio.stop()
        voice.stop()
        ui.listening = false
        ui.amplitude = 0
        speechActive = false
        utteranceCommit?.cancel()
        utteranceFinals = []
        segmentAlternatives = []
        utteranceAlternatives = []
        if let issue {
            ui.status = issue
            ui.log(issue)
            ui.expanded = true
        }
    }
    func speech(_ active: Bool) {
        guard !stopped, active || speechActive else { return }
        lastVoice = Date()
        speechActive = active
        if active {
            audio.hush()
            voice.cancel()
            if ui.sendReview != nil { cancelSend() }
            if sending { pause() }
        } else if universalMode, !utteranceFinals.isEmpty {
            scheduleUtteranceCommit()
        }
    }
    func level(_ rms: Float) {
        guard !stopped else { return }
        ui.amplitude = min(1, rms * 18)
        if rms < noiseFloor * 2 { noiseFloor = max(0.0008, 0.97 * noiseFloor + 0.03 * rms) }
        if rms > max(0.012, noiseFloor * 3.5) {
            lastVoice = Date()
            if audio.speaking {
                audio.hush()
                ui.log("Playback interrupted")
            }
            voice.cancel()
        }
    }
    private func speak(_ line: String) {
        reply?.cancel()
        reply = Task {
            do {
                while Date().timeIntervalSince(lastVoice) < 0.3 { try await Task.sleep(for: .milliseconds(80)) }
                try Task.checkCancellation()
                if !stopped && !ui.paused { voice.speak(line) }
            } catch {}
        }
    }
    private func cancel() {
        clearSendReview()
        if dispatched, working, desktopGoal != nil { interruptedDesktopStep = true }
        dispatched = false
        sending = false
        revision.advance()
        if work != nil { ui.log("Cancelled revision \(revision.number-1)") }
        if universalMode, let work { agentBarrier = work }
        work?.cancel()
        work = nil
        reply?.cancel()
        audio.hush()
        voice.cancel()
    }
    func pause() {
        let interruptedDelivery = sending && dispatched
        cancel()
        agentPreview?.cancel()
        ui.paused = true
        ui.status = interruptedDelivery ? "Send interrupted · check the conversation" : "Paused · say “continue”"
        if universalMode {
            // A manual interruption must not discard a finalized instruction
            // or authorize the window the user switched to.
            if !utteranceFinals.isEmpty { scheduleUtteranceCommit() }
        } else { markBoundary() }
    }
    func resume() {
        guard ui.paused, !stopped else { return }
        ui.paused = false
        ui.status = "Listening"
        if universalMode {
            if let target = desktop.target {
                guard (try? desktop.validate()) != nil else {
                    ui.paused = true
                    ui.status = "Return to the original \(target.app.name) window, then continue"
                    return
                }
                desktop.restartObservation()
            }
            if agentMemory.pending { scheduleAgent() }
            else { drainQueuedAgentInstruction() }
            return
        }
        if mailCommand != nil {
            scheduleMail()
            return
        }
        if let desktopGoal, finishedDesktop.count < desktopGoal.steps.count {
            if interruptedDesktopStep {
                self.desktopGoal = nil
                finishedDesktop = []
                ui.status = "Action interrupted · check the app before retrying"
                return
            }
            desktop.restartObservation()
            scheduleDesktop()
            return
        }
        if !goal.held, done.count < goal.steps.count, openIfRequired(goal) { schedule() }
    }
    func stop() {
        stopped = true
        cancel()
        microphone?.cancel()
        warm?.cancel()
        agentPreview?.cancel()
        utteranceCommit?.cancel()
        utteranceFinals = []
        segmentAlternatives = []
        utteranceAlternatives = []
        agentMemory.discardQueue()
        audio.stop()
        desktop.clear()
        chrome.close()
        voice.stop()
        brain.stop()
        groundingIdle?.cancel()
        groundingBrain?.stop()
        groundingBrain = nil
    }

    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if universalMode {
            acceptAgentInstruction(trimmed)
            return
        }
        if ui.sendReview != nil { cancelSend() }
        markBoundary()
        receive(trimmed, true, rawCommand: trimmed)
    }

    private func markBoundary() {
        if buffer.partial.isEmpty { buffer.history = "" }
        speechPrefix = []
        baseline = buffer.text.cleaned
        lastHeard = ""
        fresh = true
    }

    func receive(_ value: String, _ final: Bool, range: Range<Double>? = nil, rawCommand: String? = nil) {
        guard !stopped else { return }
        if universalMode {
            receiveAgent(value, final: final, range: range)
            return
        }
        let before = buffer.text.cleaned
        let wasFinal = buffer.partial.isEmpty
        guard buffer.update(value, final: final, range: range) else { return }
        let full = buffer.text.cleaned
        if full == before || full.isEmpty {
            if final, !working, finishedDesktop == desktopGoal?.steps { markBoundary() }
            return
        }
        let elapsed = Date().timeIntervalSince(lastText)
        let continuation =
            full.hasPrefix(before + " ")
            && String(full.dropFirst(before.count + 1)).matches("^(?:and|then|actually|instead|i mean|wait)(?: |$)")
        let suffix = String(full.dropFirst(min(before.count + 1, full.count)))
        let startsCommand = suffix.matches(#"^(?:open|launch|search|find|look|scroll|go|click|show|select|stop|pause|continue|resume|keep going|hold on|please|can you|could you|check|draft|write|prepare|make|revise|edit|rewrite|update|alter|change|send|read|summari[sz]e|put|copy|create|switch|tell|sets?|adds?|compare|analyse|analyze)\b"#)
        if !continuation && (elapsed > 1.4 || wasFinal && startsCommand) && !before.isEmpty
            && full.hasPrefix(before + " ") && !before.hasSuffix("actually") && !before.hasSuffix("search for")
            && !Goal.parse(before).incomplete
        {
            baseline = before
            speechPrefix = working ? (desktopGoal?.steps ?? []) : []
            fresh = speechPrefix.isEmpty
            lastHeard = ""
        }
        lastText = Date()
        let text = full.hasPrefix(baseline + " ") ? String(full.dropFirst(baseline.count + 1)) : full
        guard text != lastHeard else { return }
        lastHeard = text
        ui.completed = ""
        ui.transcript = String(text.suffix(170))
        ui.log("Command updated")
        audio.hush()
        voice.cancel()
        reply?.cancel()
        let new = Goal.parse(text, previous: goal.steps.isEmpty ? previous : goal)
        if new.stop {
            ui.stop()
            return
        }
        if new.pause {
            if !new.steps.isEmpty {
                var draft = new
                draft.pause = false
                if fresh && !new.corrected { done = [] }
                done = Array(zip(done, draft.steps).prefix { $0 == $1 }.map { $0.0 })
                goal = draft
            }
            pause()
            if let q = goal.query, done.isEmpty { ui.status = "Paused · " + q }
            return
        }
        if new.resume {
            resume()
            markBoundary()
            return
        }
        if text.matches(#"^(?:cancel (?:the )?send|don.t send(?: it| that)?|never mind sending)$"#) {
            cancelSend()
            return
        }
        let app = speechPrefix.isEmpty ? (desktop.target?.app ?? desktopGoal?.openingApp) :
            (DesktopGoal(steps: speechPrefix).openingApp ?? desktop.target?.app)
        let explicitGmail = text.matches(#"^(?:check|open|show me|look at|read) (?:my |the )?(?:gmail|g mail)\b"#)
        if !text.matches(#"^(?:open|launch|start) (?:google )?chrome\b"#), !explicitGmail,
           var next = DesktopGoal.parse(text, active: app, drafting: desktopReplyContext, original: rawCommand) {
            if !speechPrefix.isEmpty && !text.matches(#"^(?:actually|instead|wait|stop|pause)\b"#) {
                next.steps = speechPrefix + next.steps
            }
            applyDesktop(next, text: text)
            return
        }
        if mail.opened, desktop.target == nil,
            ["send it", "send this draft", "send the draft", "send this reply", "send the reply"].contains(text) {
            requestGmailReview()
            return
        }
        if var command = MailCommand.parse(text, editing: writtenDraft != nil || mailCommand != nil) {
            if command == mailCommand && working { return }
            if case .revise(let revision) = command, writtenDraft == nil, case .draft(let original) = mailCommand {
                command = .draft([original, revision].filter { !$0.isEmpty }.joined(separator: ". "))
            }
            cancel()
            chrome.stopFrames()
            desktop.clear()
            desktopGoal = nil
            finishedDesktop = []
            ui.activeApp = "Gmail in Safari"
            goal = Goal()
            done = []
            pending = nil
            mailCommand = command
            ui.paused = false
            scheduleMail()
            return
        }
        if new.unsupported {
            pause()
            ui.status = "Ask for a draft or request a send review"
            return
        }
        if ui.paused {
            guard !new.steps.isEmpty, !new.held, full.hasPrefix(baseline + " ") || baseline.isEmpty else { return }
            if new.corrected && text.matches(#"^(actually|instead|i mean|scratch that)\b"#) {
                done = Array(zip(done, new.steps).prefix { $0 == $1 }.map { $0.0 })
                goal = new
                ui.status = "Paused · " + (new.query ?? "say “continue”")
                return
            }
            ui.paused = false
        }
        if new.held {
            cancel()
            goal.held = true
            ui.status = "Listening for the change…"
            return
        }
        if new.steps.isEmpty {
            if work != nil, desktopGoal != nil,
                !text.matches(#"^(?:actually|instead|stop|pause|wait|hold|cancel|scratch)\b"#) {
                // A new fragment that cannot yet be interpreted must not
                // interrupt an already-dispatched action or its pending queue.
                ui.log("Follow-up awaiting interpretation")
                return
            }
            if new.incomplete {
                cancel()
                ui.status = "Listening for the rest…"
                return
            }
            if fresh && !text.matches("^(actually|wait|instead|stop|pause|hold|no|cancel|scratch)") {
                if text.matches(#"^(?:open|launch|start|check|find|show|read|create|make|go to|tell me|calculate|compute|can you|could you|what|where|how)\b"#) {
                    applyDesktop(DesktopGoal(steps: [.interpret(text)]), text: text)
                }
                return
            }
            cancel()
            ui.status = "Listening"
            return
        }
        guard openIfRequired(new) else { return }
        desktop.clear()
        desktopGoal = nil
        finishedDesktop = []
        ui.activeApp = "Chrome"
        mailCommand = nil
        // Retain only the completed common prefix, so appending a command never
        // repeats a committed search. A correction invalidates all other work.
        let independent = fresh && !new.corrected
        fresh = false
        if new == goal && !independent && (work != nil || done == goal.steps) { return }
        // Extending the unfinished tail shouldn't interrupt the same action in flight.
        if !independent, work != nil, goal.steps.indices.contains(done.count),
            new.steps.starts(with: goal.steps.prefix(done.count + 1)) {
            goal = new
            return
        }
        cancel()
        if independent { done = [] }
        done = Array(zip(done, new.steps).prefix { $0 == $1 }.map { $0.0 })
        if !goal.steps.isEmpty { previous = goal }
        goal = new
        if let q = new.query, done.isEmpty { ui.status = "Search · " + q }
        if new.corrected && new.query != previous.query, let q = new.query {
            speak("Switching to " + String(q.prefix(65)))
        }
        schedule()
    }

    func receiveAlternatives(_ options: [String]) {
        segmentAlternatives = options
    }

    private func receiveAgent(_ value: String, final: Bool, range: Range<Double>?) {
        let alternatives = final ? segmentAlternatives : []
        if final { segmentAlternatives = [] }
        guard buffer.update(value, final: final, range: range) else { return }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if firstAgentInput == nil { firstAgentInput = Date() }
        if final {
            agentPreview?.cancel()
            previewApp = nil
            if speechActive, !utteranceFinals.isEmpty,
                Self.canCommitPrefix(utteranceFinals.joined(separator: " "), before: text) {
                commitFinalizedUtterance()
                guard !stopped else { return }
            }
            utteranceFinals.append(text)
            let distinct = alternatives.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.cleaned != text.cleaned }
            if !distinct.isEmpty {
                utteranceAlternatives.append("Heard '\(text.prefix(100))'; alternatives " + distinct.prefix(3).map { "'\($0.prefix(100))'" }.joined(separator: ", "))
            }
            ui.transcript = String(utteranceFinals.joined(separator: " ").suffix(170))
            provisionalSpeech = ""
            scheduleUtteranceCommit()
            return
        }
        let utterance = (utteranceFinals + [text]).joined(separator: " ")
        provisionalSpeech = utterance
        ui.transcript = String(utterance.suffix(170))
        let control = text.cleaned
        if ["stop", "stop paws"].contains(control) { ui.stop(); return }
        if ["wait", "pause", "hold on"].contains(control) { pause(); return }
        // Speech can preempt stale work while the rest of the correction arrives.
        if control.matches(#"^(?:actually|instead|no wait|no no|scratch that|correction)\b"#), working {
            cancel()
            ui.status = "Listening to correction…"
        }
        if !utteranceFinals.isEmpty, utteranceCommit == nil { scheduleUtteranceCommit() }
        let candidate = DesktopApp.matchOpening(utterance.cleaned)?.0
        if candidate != previewApp { agentPreview?.cancel(); previewApp = candidate }
        guard let candidate, candidate != desktop.target?.app, !working, !ui.paused, ui.sendReview == nil,
            !agentMemory.pending, agentPreview == nil || agentPreview?.isCancelled == true else { return }
        agentPreview = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self, !stopped, !ui.paused, DesktopApp.matchOpening(provisionalSpeech.cleaned)?.0 == candidate, !working else { return }
            agentPreview = nil
            scheduleAgent(tentative: provisionalSpeech)
        }
    }

    private func scheduleUtteranceCommit() {
        utteranceCommit?.cancel()
        let delay = speechActive ? 750 : 180
        utteranceCommit = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, !stopped, !utteranceFinals.isEmpty else { return }
            utteranceCommit = nil
            let words = utteranceFinals.joined(separator: " ")
            if speechActive {
                if provisionalSpeech.isEmpty {
                    guard words.matches(#"[.!?]\s*$"#), !Self.incompleteSpeechTail(words),
                        AgentGuard.exactPayload(words) == nil else { return }
                } else {
                    let partial = String(provisionalSpeech.dropFirst(min(words.count, provisionalSpeech.count))).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard Self.canCommitPrefix(words, before: partial) else { return }
                }
            }
            commitFinalizedUtterance()
        }
    }

    private func commitFinalizedUtterance() {
        guard !utteranceFinals.isEmpty else { return }
        utteranceCommit?.cancel()
        utteranceCommit = nil
        let words = utteranceFinals.joined(separator: " ")
        let alternatives = utteranceAlternatives
        utteranceFinals = []
        utteranceAlternatives = []
        provisionalSpeech = ""
        #if LIVE_TRIAL
        if CommandLine.arguments.contains("--streamed") { ui.log("Recognized utterance: \(words)") }
        #endif
        acceptAgentInstruction(words, alternatives: alternatives)
    }

    private static func incompleteSpeechTail(_ text: String) -> Bool {
        text.cleaned.matches(#"\b(?:exactly|containing|saying|with|to|and|then|in|as|for|from|at|of|the|a|an|by|cell|row|column|named|called|open|create|write|search|type|send|actually|instead)\s*$"#)
    }

    static func canCommitPrefix(_ finalized: String, before next: String) -> Bool {
        guard !incompleteSpeechTail(finalized),
            next.cleaned.matches(#"^(?:and then|then|next|after that|open|launch|search|create|add|write|draft|check|read|find)\b"#) else { return false }
        if AgentGuard.exactPayload(finalized) != nil {
            return finalized.matches(#"[.!?]\s*$"#) &&
                next.cleaned.matches(#"^(?:and then|then|next|after that) (?:open|launch|search|create|add|write|draft|check|read|find|switch|go)\b"#)
        }
        if finalized.matches(#"[.!?]\s*$"#) { return true }
        // A clear transition can establish a new action while the speaker is
        // still talking. Literal dictation needs a definite sentence boundary.
        return next.cleaned.matches(#"^(?:and then|then|next|after that) (?:open|launch|search|create|add|write|draft|check|read|find|switch|go)\b"#)
            && !finalized.cleaned.matches(#"\b(?:exactly|exact text|saying|containing)\b"#)
            && finalized.cleaned.split(separator: " ").count >= 2
    }

    private func locateVisualTarget(_ description: String, image: Data, ticket: Int) async throws -> [Int] {
        groundingIdle?.cancel()
        if groundingBrain == nil {
            let worker = Brain()
            do {
                try await worker.start(configuration: .localGrounder)
                try check(ticket)
                groundingBrain = worker
            } catch {
                worker.stop()
                try check(ticket)
                return try await brain.groundTarget(description, image: image)
            }
        }
        guard let worker = groundingBrain else { throw LiveError("No local visual grounding model is available.") }
        defer {
            groundingIdle = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                self?.groundingBrain?.stop()
                self?.groundingBrain = nil
            }
        }
        let point = try await worker.groundTarget(description, image: image)
        try check(ticket)
        return point
    }

    /// Compose only inside an already verified message conversation. Exact
    /// dictation bypasses generation, and revisions reuse our owned draft.
    private func composeVerifiedMessage(_ request: String, in view: UniversalController.View, ticket: Int) async throws -> String? {
        guard agentMemory.requiresDraft else { return nil }
        if desktop.target?.app == .whatsapp {
            guard let chat = try? await whatsapp.conversation() else {
                try check(ticket)
                return nil
            }
            let explicitCurrent = agentMemory.instructions.contains {
                $0.cleaned.matches(#"\b(?:this|the current|the selected) (?:chat|conversation)\b"#)
            }
            guard authorizedWhatsAppRecipient == chat.recipient || explicitCurrent else { return nil }
            // A new named recipient must be selected through the contact
            // capability before the composer can be edited.
            if request.cleaned.matches(#"\b(?:message|reply|email) to\b"#),
                !request.cleaned.contains(chat.recipient.cleaned),
                !(chat.selfChat && request.cleaned.matches(#"\b(?:myself|my self|my notes|self chat)\b"#)) { return nil }
            let previous = chat.body.isEmpty ? nil : try whatsapp.previousDraft(chat)
            let body: String
            if let literal = AgentGuard.exactPayload(request) { body = literal }
            else {
                body = try await brain.replyDraft(thread: "Current conversation:\n" + chat.messages.joined(separator: "\n").suffix(3000)
                    + "\nPreviously observed source data:\n" + agentMemory.previousEvidence.suffix(2600), previous: previous,
                    instruction: request, chat: true)
            }
            try check(ticket)
            try await whatsapp.writeDraft(body, in: chat, revising: previous != nil)
            authorizedWhatsAppRecipient = chat.recipient
            return "Verified draft for \(chat.recipient): \(body)"
        }
        if desktop.target?.app == .safari, view.observation.gmailThread {
            _ = try desktop.validate()
            try await mail.open()
            _ = try desktop.validate()
            let (thread, content) = try mail.readThread()
            let previous = try? mail.verifyDraft()
            let body: String
            if let literal = AgentGuard.exactPayload(request) { body = literal }
            else { body = try await brain.replyDraft(thread: "Current conversation:\n" + content.suffix(3000)
                + "\nPreviously observed source data:\n" + agentMemory.previousEvidence.suffix(2600), previous: previous, instruction: request) }
            try check(ticket)
            _ = try desktop.validate()
            try await mail.insert(body, into: thread)
            return "Verified Gmail draft: " + (try mail.verifyDraft())
        }
        return nil
    }

    private func drainQueuedAgentInstruction() {
        guard universalMode, !stopped, !ui.paused, !working, !sending, ui.sendReview == nil,
            let next = agentMemory.dequeue() else { return }
        acceptAgentInstruction(next.text, queued: next, alternatives: next.speechAlternatives)
    }

    private func acceptAgentInstruction(_ text: String, queued: QueuedAgentInstruction? = nil, alternatives: [String] = []) {
        guard !stopped else { return }
        if firstAgentInput == nil { firstAgentInput = Date() }
        agentPreview?.cancel()
        let control = text.cleaned
        if ["stop", "stop paws", "stop listening"].contains(control) { ui.stop(); return }
        if ["wait", "pause", "hold on"].contains(control) { pause(); return }
        if ["continue", "resume", "keep going"].contains(control) {
            if ui.paused { resume() }
            else if agentMemory.pending, !working { scheduleAgent() }
            else { drainQueuedAgentInstruction() }
            return
        }
        if AgentGuard.isSendCancellation(text) { cancelSend(); return }
        // Independent spoken stages enter the ordered queue. A correction
        // supersedes active work, while ordinary follow-ups cannot interrupt
        // an unfinished app transition or mutate its document scope.
        let correction = control.matches(#"^(?:actually|instead|no\b|wait\b|scratch that|correction|change\b|make it\b)"#)
        let continuation = AgentGuard.isFollowUp(text)
        let namedOpening = DesktopApp.matchOpening(control)
        let currentWindow = AgentGuard.requestsCurrentWindow(text)
        if queued == nil, !correction, (working && agentMemory.pending || ui.paused && agentMemory.pending || sending || ui.sendReview != nil) {
            let reference = currentWindow ? (try? desktop.validate()) : nil
            agentMemory.enqueue(QueuedAgentInstruction(text: text, referencedWindow: reference,
                referencedDocument: reference == nil ? nil : desktop.boundDocument, speechAlternatives: alternatives))
            ui.transcript = String(text.suffix(170))
            ui.log("Follow-up queued after the active task · \(agentMemory.queued.count) waiting")
            return
        }
        let unresolvedOpening = control.sub(#"^(?:and then|then|next|after that|actually|instead) "#)
        if namedOpening == nil,
            unresolvedOpening.matches(#"^(?:open|launch|switch to|go to) "#),
            AgentGuard.creationClause(unresolvedOpening) != nil {
            cancel()
            agentMemory.instruct(text, alternatives: alternatives)
            ui.transcript = String(text.suffix(170))
            ui.status = "Waiting for clarification"
            ui.answer = "Which application should I open for the new document?"
            ui.expanded = true
            speak(ui.answer)
            return
        }
        cancel()
        if !agentMemory.pending || (correction && (namedOpening?.1 ?? control).matches(#"\b(?:create|make|start) (?:a )?(?:new|blank) (?:document|note|worksheet|spreadsheet|report)\b"#)) {
            creationBaseline = desktop.creationGeneration
        }
        let hasHistory = !agentMemory.instructions.isEmpty
        if continuation && !hasHistory && namedOpening == nil && !currentWindow {
            ui.status = "Waiting for clarification"
            ui.answer = "Which application or document should I change?"
            ui.expanded = true
            return
        }
        if !agentMemory.pending && !continuation, desktop.target != nil,
            (try? desktop.validate()) == nil {
            // Release a stale active binding without forgetting other
            // explicitly selected windows in the same live session.
            desktop.clear()
        }
        if let (app, _) = namedOpening {
            if desktop.target?.app != app { desktop.clear() }
        } else if currentWindow, let queued {
            guard let reference = queued.referencedWindow, let current = try? desktop.validate(),
                reference.pid == current.pid, CFEqual(reference.ax, current.ax),
                queued.referencedDocument == desktop.boundDocument else {
                agentMemory.instruct(text, alternatives: alternatives)
                ui.status = "Waiting for clarification"
                ui.answer = "Which window should I use for the queued instruction?"
                ui.expanded = true
                return
            }
        } else if currentWindow {
            // Only an explicit user instruction can bind to an arbitrary
            // currently focused window. Never implicitly follow focus.
            do {
                try desktop.attachForeground()
            } catch {
                ui.status = error.localizedDescription
                ui.expanded = true
                return
            }
        }
        ui.transcript = String(text.suffix(170))
        ui.completed = ""
        agentMemory.instruct(text, continuing: continuation && hasHistory && namedOpening == nil, alternatives: alternatives)
        if ui.paused {
            ui.status = "Paused · say continue to apply the new instruction"
            return
        }
        ui.log("Updated session goal")
        scheduleAgent()
    }

    private func scheduleAgent(tentative: String? = nil) {
        guard !stopped, !ui.paused, work == nil else { return }
        let ticket = revision.number
        let predecessor = agentBarrier
        work = Task { [weak self] in
            guard let self else { return }
            defer {
                if revision.number == ticket {
                    work = nil
                    dispatched = false
                    if tentative == nil { drainQueuedAgentInstruction() }
                }
            }
            await predecessor?.value
            do {
                try check(ticket)
                var failures = 0
                var previousAction: AgentDecision?
                var repeated = 0
                var attemptedDirectCapability = false
                var attemptedDocumentRevision = false
                var attemptedArtifactComposition = false
                var attemptedMessageDraft = false
                var attemptsByState: [String: [AgentDecision]] = [:]
                var verificationAttempts: [String: Int] = [:]
                let initial = tentative ?? (agentMemory.instructions.count == 1 && agentMemory.receipts.isEmpty ? agentMemory.goal : "")
                let openingText = tentative ?? (desktop.target == nil
                    ? agentMemory.instructions.last(where: { DesktopApp.matchOpening($0.cleaned) != nil })
                    : agentMemory.instructions.last) ?? ""
                // Resolve explicit app intent before inspecting any window.
                // Partial speech may open only a specifically named app.
                if let (app, _) = DesktopApp.matchOpening(openingText.cleaned), desktop.target?.app != app {
                    let opening = AgentDecision(op: .open, target: app.name, text: "", progress: "")
                    let receipt = try await agent.execute(opening, in: UniversalController.unboundView) { try check(ticket) }
                    try check(ticket)
                    ui.log(receipt)
                    if tentative != nil { return }
                    agentMemory.record(receipt)
                } else if tentative != nil {
                    return
                }
                for _ in 0..<(tentative == nil ? 80 : 1) {
                    try check(ticket)
                    if agentMemory.requiresNewDocument, desktop.creationGeneration > creationBaseline,
                        let created = desktop.lastCreatedDocument, let active = try? desktop.validate(),
                        created.pid == active.pid, CFEqual(created.ax, active.ax),
                        agentMemory.requiredDocumentApp == nil || agentMemory.requiredDocumentApp == active.app {
                        agentMemory.record("Verified new document opened during the interrupted action. The task-owned document is still selected.")
                    }
                    ui.status = "Understanding current screen…"
                    var view = try await agent.observe(goal: tentative ?? agentMemory.goal)
                    try check(ticket)
                    ui.activeApp = view.observation.app
                    // Opening a named installed application is a general
                    // desktop primitive. Resolve its identity directly from
                    // the user's words, never from text inside the active app.
                    if !attemptedDirectCapability, tentative == nil, !initial.isEmpty, agentMemory.instructions.count == 1,
                        !agentMemory.receipts.contains(where: { $0.hasPrefix("Verified") }) {
                        attemptedDirectCapability = true
                        #if LIVE_TRIAL
                        if CommandLine.arguments.contains("--trace-controls") {
                            ui.log("OBSERVATION \(view.observation.app) · \(view.observation.window) · frame \(view.observation.image != nil) · \(view.observation.controls.joined(separator: " | "))")
                        }
                        #endif
                        do {
                            let keypadVersion = agentMemory.instructions.count
                            if let (opened, remainder) = DesktopApp.matchOpening(initial.cleaned),
                                remainder.isEmpty, view.snapshot?.target.app == opened {
                                let result = "Opened \(opened.name)."
                                agentMemory.remember(view.observation)
                                agentMemory.complete(result)
                                ui.completed = result
                                ui.status = "Listening"
                                speak(result)
                                return
                            }
                            if let result = try await agent.explicitKeypad(initial, in: view, check: { try check(ticket) }) {
                                try check(ticket)
                                agentMemory.record(result)
                                if agentMemory.instructions.count != keypadVersion { continue }
                                agentMemory.complete(result)
                                ui.completed = result
                                ui.answer = result
                                ui.status = "Listening"
                                ui.log(result)
                                speak(result)
                                return
                            }
                            if let result = try await agent.explicitDocument(initial, in: view, check: { try check(ticket) }) {
                                try check(ticket)
                                agentMemory.record(result)
                                ui.log(result)
                                if agentMemory.instructions.count != keypadVersion { continue }
                                if result.hasPrefix("Verified new document contains") {
                                    agentMemory.complete(result)
                                    ui.completed = result
                                    ui.status = "Listening"
                                    speak(result)
                                    return
                                }
                                view = try await agent.observe(goal: agentMemory.goal)
                                try check(ticket)
                            }
                            if desktop.target?.app == .whatsapp, let contact = AgentGuard.contactIntent(initial) {
                                let recipient = try await whatsapp.openChat(contact)
                                try check(ticket)
                                authorizedWhatsAppRecipient = recipient
                                let result = "Conversation verified: " + recipient
                                agentMemory.record(result)
                                agentMemory.complete(result)
                                ui.completed = result
                                ui.status = "Listening"
                                speak("Opened \(recipient).")
                                return
                            }
                            if ["Safari", "Google Chrome", "Firefox", "Microsoft Edge"].contains(view.observation.app),
                                let search = AgentGuard.searchIntent(initial) {
                                let action = AgentDecision(op: .navigate, target: "search", text: search.query, progress: "")
                                let receipt = try await agent.execute(action, in: view) { try check(ticket) }
                                try check(ticket)
                                agentMemory.record(receipt)
                                if !search.hasFollowingStep {
                                    agentMemory.complete(receipt)
                                    ui.completed = receipt
                                    ui.status = "Listening"
                                    speak("Search results are open.")
                                    return
                                }
                                if view.observation.app == "Safari", let following = search.followingStep,
                                    following.matches(#"^(?:open|click|select) "#),
                                    !following.matches(#"\b(?:and then|then|afterward)\b"#) {
                                    if !brain.ready { await warm?.value }
                                    try check(ticket)
                                    if let result = try await desktop.interface(.safari, request: following, choose: { candidates in
                                        try check(ticket)
                                        if let exact = AgentGuard.exactSearchCandidate(query: search.query, following: following, titles: candidates.map(\.title)) { return exact }
                                        return try await brain.choose(search.query + ". " + following, items: candidates)
                                    }) {
                                        try check(ticket)
                                        let observed = try await agent.observe(goal: agentMemory.goal)
                                        try check(ticket)
                                        agentMemory.record(result)
                                        agentMemory.remember(observed.observation)
                                        agentMemory.complete(result)
                                        ui.completed = result
                                        ui.status = "Listening"
                                        speak("The requested result is open.")
                                        return
                                    }
                                }
                                view = try await agent.observe(goal: agentMemory.goal)
                                try check(ticket)
                            }
                            if let result = try await agent.explicitControl(initial, in: view, check: { try check(ticket) }) {
                                agentMemory.record(result)
                                let observed = try await agent.observe(goal: agentMemory.goal)
                                try check(ticket)
                                agentMemory.remember(observed.observation)
                                agentMemory.complete(result)
                                ui.completed = result
                                ui.status = "Listening"
                                speak(result)
                                return
                            }
                        } catch {
                            try check(ticket)
                            agentMemory.record("Direct desktop capability could not verify the result: \(error.localizedDescription)")
                        }
                    }
                    if !brain.ready { await warm?.value }
                    try check(ticket)
                    guard brain.ready else { throw LiveError("The local action model isn't ready.") }
                    if !attemptedArtifactComposition, agentMemory.requiresNewDocument,
                        let request = agentMemory.instructions.last, AgentGuard.standaloneCreation(request, app: view.observation.app),
                        AgentGuard.literalDocumentRequest(request, app: view.observation.app) == nil {
                        attemptedArtifactComposition = true
                        do {
                            ui.status = "Composing the requested document…"
                            let worksheet = ["Numbers", "Microsoft Excel"].contains(view.observation.app)
                            let payload = try await brain.composeArtifact(instruction: request, evidence: agentMemory.artifactEvidence, worksheet: worksheet)
                            try check(ticket)
                            let receipt = try await agent.execute(AgentDecision(op: .newDocument, target: "", text: payload, progress: ""), in: view) { try check(ticket) }
                            try check(ticket)
                            agentMemory.record(receipt)
                            ui.log(receipt)
                            view = try await agent.observe(goal: agentMemory.goal)
                            try check(ticket)
                            if agentMemory.supportsCompletion(in: view.observation),
                                try await brain.verifyOutcome(goal: agentMemory.goal, observation: view.observation,
                                    receipts: agentMemory.receipts, priorEvidence: agentMemory.artifactEvidence).complete {
                                try check(ticket)
                                agentMemory.remember(view.observation)
                                agentMemory.complete(receipt)
                                ui.completed = "Document verified"
                                ui.status = "Listening"
                                speak("The document is ready.")
                                return
                            }
                        } catch {
                            try check(ticket)
                            agentMemory.record("Artifact composition could not be verified: \(error.localizedDescription)")
                        }
                    }
                    // A request to send an owned draft can go straight to an
                    // exact recipient/body review. No click or key sends it.
                    if agentMemory.sendRequested, !agentMemory.requiresDraft,
                        desktop.target?.app == .whatsapp || view.observation.gmailThread {
                        if let preview = try? await (desktop.target?.app == .whatsapp ? whatsapp.review() : mail.review()) {
                            try check(ticket)
                            showReview(preview)
                            agentMemory.complete("Delivery review prepared for \(preview.recipient).")
                            ui.completed = "Message review ready"
                            return
                        }
                    }
                    if !attemptedMessageDraft, agentMemory.requiresDraft, let request = agentMemory.instructions.last {
                        do {
                            if let result = try await composeVerifiedMessage(request, in: view, ticket: ticket) {
                                attemptedMessageDraft = true
                                try check(ticket)
                                agentMemory.record(result)
                                ui.log(result)
                                if agentMemory.sendRequested {
                                    let preview = try await desktop.target?.app == .whatsapp ? whatsapp.review() : mail.review()
                                    try check(ticket)
                                    showReview(preview)
                                    agentMemory.complete("Delivery review prepared for \(preview.recipient).")
                                    ui.completed = "Message review ready"
                                    return
                                } else if !request.cleaned.matches(#"\b(?:and then|then|afterward|after that) (?:open|create|search|write|add|find|read|save)\b"#) {
                                    agentMemory.complete(result)
                                    ui.completed = "Message draft verified"
                                    ui.status = "Listening"
                                    speak("The draft is ready.")
                                    return
                                }
                                view = try await agent.observe(goal: agentMemory.goal)
                                try check(ticket)
                            }
                        } catch {
                            try check(ticket)
                            attemptedMessageDraft = true
                            agentMemory.record("Message draft could not be verified: \(error.localizedDescription)")
                        }
                    }
                    if !attemptedDocumentRevision, !agentMemory.requiresNewDocument,
                        let request = agentMemory.instructions.last, AgentGuard.isDocumentRevision(request),
                        let target = try agent.revisionTarget(in: view) {
                        attemptedDocumentRevision = true
                        do {
                            ui.status = "Revising the selected document…"
                            let revised = try await brain.editDocument(source: target.source, instruction: request,
                                evidence: agentMemory.revisionEvidence(for: request))
                            try check(ticket)
                            let action = AgentDecision(op: .type, target: target.id, text: revised, progress: "")
                            let receipt = try await agent.execute(action, in: view, expectedText: target.source) { try check(ticket) }
                            try check(ticket)
                            agentMemory.record(receipt)
                            ui.log(receipt)
                            if receipt.hasPrefix("Verified editable field") {
                                view = try await agent.observe(goal: agentMemory.goal)
                                try check(ticket)
                                agentMemory.remember(view.observation)
                                if agentMemory.revisionOnly {
                                    agentMemory.complete(receipt)
                                    ui.completed = "Document revision verified"
                                    ui.status = "Listening"
                                    speak("Updated the document.")
                                    return
                                }
                            }
                        } catch {
                            try check(ticket)
                            agentMemory.record("Document patch could not be verified: \(error.localizedDescription)")
                        }
                    }
                    if agentMemory.instructions.count == 1, let request = agentMemory.instructions.first,
                        AgentGuard.readsCurrentState(request), view.snapshot != nil {
                        let observedVersion = agentMemory.instructions.count
                        let answer = try await brain.answerVisible(request, content: view.observation.content,
                            image: view.observation.content.isEmpty ? view.observation.image : nil)
                        try check(ticket)
                        if agentMemory.instructions.count != observedVersion { continue }
                        agentMemory.remember(view.observation)
                        agentMemory.complete(answer)
                        ui.completed = "Read current window"
                        ui.answer = answer
                        ui.expanded = true
                        ui.status = "Listening"
                        speak(answer)
                        return
                    }
                    if tentative == nil, agentMemory.plan.isEmpty {
                        let needsPlan = agentMemory.goal.split(whereSeparator: \.isWhitespace).count > 40 || failures >= 2
                        if needsPlan {
                            ui.status = "Planning the task…"
                            let planningVersion = agentMemory.instructions.count
                            let plan = try await brain.planAgent(context: agentMemory.context, observation: view.observation)
                            try check(ticket)
                            if agentMemory.instructions.count != planningVersion { continue }
                            agentMemory.setPlan(plan)
                        } else { agentMemory.setPlan("Complete the stated goal from the current observed state.") }
                    }
                    let context = tentative.map { "Provisional user speech: " + $0 } ?? agentMemory.context
                    let decisionVersion = agentMemory.instructions.count
                    let stateKey = view.observation.app + "\n" + view.observation.window + "\n" + view.signature
                    let actionScope = agentMemory.actionScope(for: view.observation.app)
                    let action: AgentDecision
                    do {
                        action = try await brain.decideAgent(context: context, observation: view.observation, tentative: tentative != nil,
                            blocked: attemptsByState[stateKey] ?? [], scope: actionScope, reviewAllowed: agentMemory.sendRequested)
                    } catch {
                        try check(ticket)
                        failures += 1
                        agentMemory.record("Decision could not be executed: \(error.localizedDescription)")
                        if failures >= 3 { throw LiveError("The local model could not select a valid action. Please clarify the requested outcome.") }
                        continue
                    }
                    try check(ticket)
                    #if LIVE_TRIAL
                    if CommandLine.arguments.contains("--universal-benchmark") { ui.log("Model decision: \(action.op.rawValue) \(action.target)") }
                    #endif
                    if tentative != nil {
                        guard action.op == .open, provisionalSpeech == tentative else { return }
                        let receipt = try await agent.execute(action, in: view) { try check(ticket) }
                        agentMemory.record(receipt)
                        ui.log(receipt)
                        return
                    }
                    if agentMemory.instructions.count != decisionVersion, [.ask, .finish, .review].contains(action.op) { continue }
                    if action.op == .ask {
                        ui.answer = action.text
                        ui.expanded = true
                        ui.status = "Waiting for clarification"
                        speak(action.text)
                        return
                    }
                    if action.op == .finish {
                        let verification = agentMemory.supportsCompletion(in: view.observation)
                            ? try await brain.verifyOutcome(goal: agentMemory.goal, observation: view.observation, receipts: agentMemory.receipts, priorEvidence: agentMemory.previousEvidence)
                            : Brain.OutcomeVerification(complete: false, evidence: [], missing: "The requested operation has not been verified.")
                        try check(ticket)
                        if agentMemory.instructions.count != decisionVersion { continue }
                        if verification.complete && !agentMemory.requiresNewDocument {
                            agentMemory.remember(view.observation)
                            agentMemory.complete(action.text)
                            ui.completed = "Outcome verified"
                            ui.answer = action.text
                            ui.expanded = !action.text.isEmpty
                            ui.status = "Listening"
                            ui.log("Outcome verified")
                            speak(action.text)
                            return
                        }
                        agentMemory.record("Unverified requirement: " + verification.missing)
                        verificationAttempts[stateKey, default: 0] += 1
                        if verificationAttempts[stateKey, default: 0] >= 2 {
                            throw LiveError("The requested outcome remains uncertain: " + verification.missing)
                        }
                        failures += 1
                    } else {
                        ui.status = "\(action.op.rawValue.capitalized) · \(action.target)"
                        do {
                            let receipt: String
                            if agentMemory.requiresNewDocument,
                                ![AgentDecision.Operation.open, .newDocument, .calculate, .wait].contains(action.op) {
                                throw LiveError("Create a distinct new document before editing the existing window.")
                            }
                            switch action.op {
                            case .calculate:
                                receipt = try LocalArithmetic.evaluate(operation: action.target, text: action.text,
                                    evidence: agentMemory.goal + "\n" + agentMemory.previousEvidence + "\n" + view.observation.content
                                        + "\n" + agentMemory.receipts.joined(separator: "\n"))
                            case .locate:
                                guard let image = view.observation.image, !AgentGuard.dangerous(action.text) else {
                                    throw LiveError("A current safe visual target is required.")
                                }
                                let point = try await locateVisualTarget(action.text, image: image, ticket: ticket)
                                let located = AgentDecision(op: .point, target: point.map(String.init).joined(separator: ","), text: "", progress: "")
                                receipt = try await agent.execute(located, in: view) { try check(ticket) }
                            case .contact:
                                let requested = action.text.cleaned
                                let instruction = agentMemory.goal.cleaned
                                let selfRequest = WhatsAppCopy.selfRequest(requested) &&
                                    instruction.matches(#"\b(?:myself|my self|self chat|my notes|message yourself)\b"#)
                                guard !requested.isEmpty, instruction.contains(requested) || selfRequest else {
                                    throw LiveError("Confirm the exact contact name before opening a conversation.")
                                }
                                let recipient = try await whatsapp.openChat(action.text)
                                authorizedWhatsAppRecipient = recipient
                                receipt = "Conversation verified: " + recipient
                            case .draft:
                                if desktop.target?.app == .whatsapp {
                                    let chat = try await whatsapp.conversation()
                                    try check(ticket)
                                    let explicitCurrent = agentMemory.instructions.contains {
                                        $0.cleaned.matches(#"\b(?:this|the current|the selected) (?:chat|conversation)\b"#)
                                    }
                                    guard authorizedWhatsAppRecipient == chat.recipient || explicitCurrent else {
                                        throw LiveError("Identify the WhatsApp recipient before drafting.")
                                    }
                                    authorizedWhatsAppRecipient = chat.recipient
                                    try await whatsapp.writeDraft(action.text, in: chat, revising: !chat.body.isEmpty)
                                    receipt = "Verified draft for \(chat.recipient): \(action.text)"
                                } else if desktop.target?.app == .safari,
                                    view.snapshot?.nodes.contains(where: { $0.role == "AXWebArea" && DesktopAX.url($0.ax).flatMap(GmailAddress.init) != nil }) == true {
                                    try await mail.open()
                                    let (address, _) = try mail.readThread()
                                    try check(ticket)
                                    try await mail.insert(action.text, into: address)
                                    receipt = "Verified Gmail draft: " + (try mail.verifyDraft())
                                } else { throw LiveError("Use a visible editable field, or open a supported message composer.") }
                            case .review:
                                guard agentMemory.sendRequested else { throw LiveError("Ask the user whether to prepare a send review.") }
                                let preview = try await desktop.target?.app == .whatsapp ? whatsapp.review() : mail.review()
                                try check(ticket)
                                showReview(preview)
                                agentMemory.complete("Delivery review prepared for \(preview.recipient).")
                                ui.completed = "Message review ready"
                                return
                            default:
                                if [.open, .navigate].contains(action.op) { agentMemory.remember(view.observation) }
                                receipt = try await agent.execute(action, in: view,
                                    allowExistingGrid: agentMemory.instructions.contains(where: AgentGuard.requestsCurrentWindow)) { try check(ticket) }
                            }
                            try check(ticket)
                            agentMemory.record(receipt, progress: action.progress)
                            ui.log(receipt)
                            ui.completed = receipt
                            failures = receipt.hasPrefix("No observed") ? failures + 1 : 0
                            if action.op != .wait { attemptsByState[stateKey, default: []].append(action) }
                            if agentMemory.instructions.count == decisionVersion, receipt.hasPrefix("Verified"),
                                [.type, .newDocument, .gridWrite, .draft].contains(action.op) {
                                let current = try await agent.observe(goal: agentMemory.goal)
                                try check(ticket)
                                if !agentMemory.requiresNewDocument, agentMemory.supportsCompletion(in: current.observation) {
                                    let verification = try await brain.verifyOutcome(goal: agentMemory.goal, observation: current.observation, receipts: agentMemory.receipts, priorEvidence: agentMemory.previousEvidence)
                                    try check(ticket)
                                    if agentMemory.instructions.count != decisionVersion { continue }
                                    if verification.complete {
                                        let result = "Requested outcome verified in \(current.observation.app)."
                                        agentMemory.remember(current.observation)
                                        agentMemory.complete(result)
                                        ui.completed = "Outcome verified"
                                        ui.status = "Listening"
                                        ui.log(result)
                                        speak(result)
                                        return
                                    }
                                    agentMemory.record("Unverified requirement: " + verification.missing)
                                }
                            }
                        } catch {
                            try check(ticket)
                            agentMemory.record("Action failed: \(error.localizedDescription)", progress: action.progress)
                            ui.log(error.localizedDescription)
                            failures += 1
                            attemptsByState[stateKey, default: []].append(action)
                        }
                    }
                    if previousAction == action { repeated += 1 } else { repeated = 0 }
                    previousAction = action
                    if failures == 2 { agentMemory.setPlan("") }
                    if failures >= 4 || repeated >= 3 { throw LiveError("I couldn't verify further progress. Tell me how to continue.") }
                }
                if tentative == nil { throw LiveError("The action budget was reached. Say continue to resume the same goal.") }
            } catch {
                if revision.number == ticket, !stopped, !Task.isCancelled {
                    ui.status = error.localizedDescription
                    ui.log(ui.status)
                    if tentative == nil { ui.expanded = true }
                }
            }
        }
    }
    private func applyDesktop(_ next: DesktopGoal, text: String) {
        let independent = fresh && desktopGoal != nil
        fresh = false
        if !independent, next == desktopGoal, work != nil || finishedDesktop == next.steps { return }
        if !independent, let current = desktopGoal, work != nil, current.steps.indices.contains(finishedDesktop.count),
            next.steps.starts(with: current.steps.prefix(finishedDesktop.count + 1)) {
            desktopGoal = next
            ui.log("Queued follow-up")
            return
        }
        let hold = ui.paused && text.matches(#"^(?:actually|instead|i mean|scratch that)\b"#)
        cancel()
        chrome.stopFrames()
        mailCommand = nil
        goal = Goal()
        done = []
        pending = nil
        finishedDesktop = independent ? [] : Array(zip(finishedDesktop, next.steps).prefix { $0 == $1 }.map(\.0))
        desktopGoal = next
        if hold { return }
        interruptedDesktopStep = false
        ui.paused = false
        if case .open? = next.steps.dropFirst(finishedDesktop.count).first {
            desktop.clear()
        } else { desktop.restartObservation() }
        scheduleDesktop()
    }

    private func scheduleDesktop() {
        guard !stopped, !ui.paused, let desktopGoal, finishedDesktop.count < desktopGoal.steps.count else { return }
        let ticket = revision.number
        work = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == revision.number { work = nil } }
            do {
                while let current = self.desktopGoal, current.steps.indices.contains(finishedDesktop.count) {
                    try check(ticket)
                    let step = current.steps[finishedDesktop.count]
                    while requiresQuiet(step, index: finishedDesktop.count) {
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    try check(ticket)
                    let start = ContinuousClock.now
                    let result = try await performDesktop(step, ticket)
                    try check(ticket)
                    dispatched = false
                    finishedDesktop.append(step)
                    ui.completed = result
                    ui.log("\(result) · \(start.duration(to: .now))")
                }
                if ui.sendReview == nil { ui.status = "Listening" }
                if buffer.partial.isEmpty { markBoundary() }
            } catch {
                guard ticket == revision.number, !stopped, !Task.isCancelled else { return }
                dispatched = false
                ui.accessibilityNeeded = !AXIsProcessTrusted()
                ui.status = error.localizedDescription
                ui.log(ui.status)
                markBoundary()
            }
        }
    }

    private func requiresQuiet(_ step: DesktopInstruction, index: Int) -> Bool {
        switch step {
        case .open: return false
        case .chat, .read:
            if (desktopGoal?.steps.count ?? 0) > index + 1 { return false }
        case .interface(_, let request):
            if (desktopGoal?.steps.count ?? 0) > index + 1,
                request.matches(#"^(?:open|search|read|summari[sz]e|find|show|scroll)\b"#) { return false }
        default: break
        }
        return (speechActive && Date().timeIntervalSince(lastVoice) < 1.25)
            || Date().timeIntervalSince(max(lastVoice, lastText)) < 0.55
    }

    private func performDesktop(_ step: DesktopInstruction, _ ticket: Int) async throws -> String {
        switch step {
        case .open(let app):
            ui.status = "Opening \(app.name)…"
            if case .newGrid? = desktopGoal?.steps.dropFirst(finishedDesktop.count + 1).first {
                try await desktop.open(app)
            } else {
                try await office.reopenGrid(in: app)
            }
            ui.activeApp = app.name
            ui.accessibilityNeeded = false
            return "\(app.name) ready"
        case .chat(let contact):
            ui.status = "Finding conversation…"
            _ = try await whatsapp.openChat(contact)
            return "WhatsApp conversation open"
        case .read(let question):
            ui.status = "Reading conversation…"
            let chat = try await whatsapp.conversation()
            let answer: String
            if chat.messages.isEmpty { answer = "I couldn't read any visible messages in this chat." }
            else {
                if !brain.ready { await warm?.value }
                try check(ticket)
                answer = try await brain.answerVisible(question, content: chat.messages.joined(separator: "\n"))
            }
            try check(ticket)
            lastDesktopText = answer
            lastSummary = answer
            ui.answer = answer
            ui.expanded = true
            speak(answer)
            return "WhatsApp conversation read"
        case .draft(let instruction), .revise(let instruction):
            let chat = try await whatsapp.conversation()
            let previous: String?
            if case .revise = step { previous = try whatsapp.previousDraft(chat) } else { previous = nil }
            ui.status = previous == nil ? "Drafting WhatsApp message…" : "Revising WhatsApp draft…"
            if !brain.ready { await warm?.value }
            try check(ticket)
            let referenced = instruction.matches(#"\b(?:report|worksheet|spreadsheet|result|summary)\b"#) ? (reportText ?? lastSummary) : nil
            let body: String
            if let referenced, previous == nil || instruction.matches(#"\b(?:with|include) (?:the |that )?report\b"#) { body = referenced }
            else { body = try await brain.replyDraft(thread: chat.messages.joined(separator: "\n"),
                previous: previous, instruction: instruction + (referenced.map { "\nVerified result: " + $0 } ?? ""), chat: true) }
            try check(ticket)
            try await whatsapp.writeDraft(body, in: chat, revising: previous != nil)
            lastDesktopText = body
            lastDraft = body
            desktopReplyContext = true
            let result = previous == nil ? "WhatsApp draft ready" : "WhatsApp draft revised"
            speak(result)
            return result
        case .prepareEmail:
            guard reportText != nil else { throw LiveError("Prepare the report first.") }
            ui.answer = "Who should receive the report by email?"
            ui.expanded = true
            speak(ui.answer)
            return "Email recipient needed"
        case .reviewSend:
            let preview = try await whatsapp.review()
            try check(ticket)
            showReview(preview)
            return "WhatsApp review ready"
        case .newNote(let text):
            ui.status = "Creating a TextEdit note…"
            try await desktop.newNote(text)
            ui.activeApp = DesktopApp.textedit.name
            return "TextEdit note ready"
        case .copyNote(let kind):
            let value: String?
            switch kind {
            case .summary: value = lastSummary
            case .draft: value = lastDraft
            case .text: value = lastDesktopText
            }
            guard let value, !value.isEmpty else { throw LiveError("There is no matching result to copy yet.") }
            ui.status = "Creating a TextEdit note…"
            try await desktop.newNote(value)
            ui.activeApp = DesktopApp.textedit.name
            return "TextEdit note ready"
        case .newGrid(let app):
            ui.status = "Creating spreadsheet…"
            try await office.newBlank(in: app, kind: "grid")
            worksheetText = ""
            return "Spreadsheet ready"
        case .gridSet(let cell, let value):
            try await office.set(cell, text: value)
            worksheetText = try await office.read()
            return "Worksheet cell updated"
        case .gridResult(let cell, let request):
            guard let lastSummary, !lastSummary.isEmpty else { throw LiveError("Search for and read the data first.") }
            if !brain.ready { await warm?.value }
            let row = try await brain.researchRow(request, source: lastSummary + "\n" + lastResearchEvidence, worksheet: worksheetText)
            try check(ticket)
            guard row.contains("\t") else { throw LiveError("I couldn't extract a verified two-column row.") }
            try await office.set(cell, text: row)
            worksheetText = try await office.read()
            return "Research row added"
        case .gridRead(let request):
            worksheetText = try await office.read()
            if !brain.ready { await warm?.value }
            let answer = try await brain.answerVisible(request + ". Explain the result with units.", content: worksheetText + "\n" + OfficeControl.numericFacts(worksheetText))
            try check(ticket)
            lastSummary = answer
            lastDesktopText = answer
            ui.answer = answer
            return "Worksheet analyzed"
        case .report(let app, let request):
            guard worksheetText.split(separator: "\n").filter({ String($0).matches(#"\t[0-9]"#) }).count >= 2 else {
                throw LiveError("Gather two verified worksheet values before preparing the comparison report.")
            }
            if !brain.ready { await warm?.value }
            let report = try await brain.writeReport(request,
                evidence: worksheetText + "\n" + OfficeControl.numericFacts(worksheetText) + "\nAnalysis:\n" + (lastSummary ?? "") + "\nResearch notes:\n" + researchNotes.suffix(12).joined(separator: "\n"))
            try check(ticket)
            try await desktop.open(app)
            try await office.newBlank(in: app, kind: "report")
            try await office.writeReport(report)
            reportText = report
            lastSummary = report
            lastDesktopText = report
            ui.answer = report
            return "Pages report ready"
        case .localFile(let app, let path):
            try await desktop.openDocument(path, in: app)
            return "\(app.name) document opened"
        case .interpret(let request):
            if !brain.ready { await warm?.value }
            try check(ticket)
            let apps = DesktopApp.allCases
            guard let found = try await brain.chooseDesktop(goal: request, content: "Available installed applications",
                history: [], options: apps.map { "Open " + $0.name }, image: nil),
                apps.indices.contains(found) else { throw LiveError("I couldn't identify an installed app for that request.") }
            try check(ticket)
            let app = apps[found]
            _ = try await performDesktop(.open(app), ticket)
            let read = request.matches(#"^(?:what|where|how|check|tell me)\b"#)
            return try await performDesktop(.interface(app, read ? "Read: " + request : request), ticket)
        case .interface(let app, let request):
            if ["com.apple.iWork.Numbers", "com.microsoft.Excel"].contains(app.bundle),
                request.matches(#"^(?:set|change|put|add|enter|write)\b"#) {
                if !brain.ready { await warm?.value }
                let intent = try await brain.interpretGrid(request, content: worksheetText)
                try check(ticket)
                return try await performDesktop(intent.research ? .gridResult(intent.cell, request) : .gridSet(intent.cell, intent.value), ticket)
            }
            ui.status = "Working in \(app.name)…"
            if let result = try await desktop.interface(app, request: request, choose: { candidates in
                if !brain.ready { await warm?.value }
                try check(ticket)
                let chosen = try await brain.choose(request, items: candidates)
                try check(ticket)
                return chosen
            }) {
                if app == .safari && request.hasPrefix("search ") { lastResearchEvidence = "" }
                return result
            }
            if !brain.ready { await warm?.value }
            try check(ticket)
            if !request.matches(#"^(?:read|show|summari[sz]e|tell|what|where|find)\b"#) {
                return try await controller.execute(request, brain: brain) { try check(ticket) }
            }
            let snapshot = try await desktop.observedSnapshot()
            var content = try desktop.visibleText(snapshot)
            if app == .safari, let research = try? await desktop.researchText(snapshot, question: request), !research.isEmpty {
                content = research + "\n" + content
            }
            var image: Data?
            if content.count < (app == .safari ? 900 : 300) {
                image = try? await desktop.windowImage()
                if let image {
                    let ocr = await DesktopVision.read(image)
                    content += "\n" + ocr.map(\.text).joined(separator: "\n")
                }
            }
            try check(ticket)
            guard !content.isEmpty || image != nil else { throw LiveError("I couldn't read this window.") }
            let answer = try await brain.answerVisible(request, content: content, image: content.count < 200 ? image : nil)
            try check(ticket)
            lastDesktopText = answer
            lastSummary = answer
            if app == .safari {
                lastResearchEvidence = String((content + "\n" + lastResearchEvidence).prefix(6500))
                let url = snapshot.nodes.first(where: { $0.role == "AXWebArea" }).flatMap { DesktopAX.url($0.ax)?.absoluteString } ?? ""
                researchNotes.append(answer + (url.isEmpty ? "" : "\nSource: " + url))
                researchNotes = Array(researchNotes.suffix(12))
            }
            ui.answer = answer
            ui.expanded = true
            speak(answer)
            return "\(app.name) window read"
        }
    }

    private func clearSendReview() {
        reviewDeadline?.cancel()
        reviewDeadline = nil
        ui.sendReview = nil
        whatsapp.revoke()
        mail.revokeReview()
    }

    func cancelSend() {
        let deliveryDispatched = sending && dispatched
        let pendingSend = universalMode && agentMemory.pending && agentMemory.sendRequested
        if universalMode { agentMemory.cancelDelivery() }
        if sending || pendingSend {
            cancel()
            if deliveryDispatched {
                ui.paused = true
                ui.status = "Send interrupted · check the conversation"
                return
            }
            if pendingSend && agentMemory.requiresDraft {
                scheduleAgent()
                return
            }
            if pendingSend { agentMemory.complete("Delivery review cancelled. Draft kept.") }
        }
        clearSendReview()
        ui.status = "Send cancelled · draft kept"
        drainQueuedAgentInstruction()
    }

    private func showReview(_ preview: DeliveryReview) {
        ui.sendReview = preview
        ui.status = "Review before sending"
        reviewDeadline?.cancel()
        reviewDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard let self, ui.sendReview?.id == preview.id else { return }
            clearSendReview()
            ui.status = "Review expired · draft kept"
        }
    }

    private func requestGmailReview() {
        cancel()
        mailCommand = nil
        do { showReview(try mail.review()) }
        catch { ui.status = error.localizedDescription }
    }

    func confirmSend(_ id: UUID) {
        guard let review = ui.sendReview, review.id == id, !review.expired, !stopped, !ui.paused, work == nil else { return }
        let ticket = revision.number
        ui.sendReview = nil
        reviewDeadline?.cancel()
        ui.status = "Sending…"
        sending = true
        work = Task { [weak self] in
            guard let self else { return }
            var delivered = false
            defer {
                if revision.number == ticket {
                    sending = false
                    dispatched = false
                    work = nil
                    if delivered { drainQueuedAgentInstruction() }
                }
            }
            do {
                let authorize: @MainActor () throws -> Void = { [self] in
                    try check(ticket)
                    dispatched = true
                }
                let verified = try await (review.app == "WhatsApp"
                    ? whatsapp.approve(id, stillApproved: authorize)
                    : mail.approve(id, stillApproved: authorize))
                try check(ticket)
                delivered = verified
                ui.completed = verified ? "Message sent" : "Send attempted · check the conversation"
                ui.status = verified ? "Listening" : ui.completed
                if verified { desktopReplyContext = false; writtenDraft = nil }
            } catch {
                if revision.number == ticket, !stopped { ui.status = error.localizedDescription }
            }
        }
    }

    private func scheduleMail() {
        guard let command = mailCommand, !ui.paused else { return }
        let ticket = revision.number
        work = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == revision.number { work = nil } }
            do {
                while Date().timeIntervalSince(max(lastVoice, lastText)) < (speechActive ? 1.2 : 0.65) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try check(ticket)
                if !mail.opened || command == .check { try await mail.open() }
                try check(ticket)
                if command == .check { try await mail.waitForContent() }
                try check(ticket)
                switch command {
                case .check:
                    if (try mail.current()).thread != nil {
                        _ = try mail.readThread()
                        ui.completed = "Gmail conversation ready"
                        speak("The Gmail conversation is open.")
                    } else {
                        let inbox = try mail.inbox()
                        ui.completed = inbox.count > 0 ? "Gmail inbox · \(inbox.count) visible emails" : "Gmail is open"
                        speak("Your Gmail inbox is open in Safari.")
                    }
                case .open(let subject):
                    try await mail.openThread(matching: subject)
                    try check(ticket)
                    _ = try mail.readThread()
                    ui.completed = "Gmail conversation open"
                    speak("The conversation is open.")
                case .draft(let instruction), .revise(let instruction):
                    let (address, thread) = try mail.readThread()
                    let previous: String?
                    if case .revise = command {
                        guard let writtenDraft, writtenDraft.address == address else {
                            throw LiveError("Draft a reply in this conversation first.")
                        }
                        previous = try mail.verifyDraft()
                    } else {
                        previous = nil
                    }
                    ui.status = previous == nil ? "Drafting reply…" : "Revising reply…"
                    if !brain.ready { await warm?.value }
                    try check(ticket)
                    let body = try await brain.replyDraft(thread: thread, previous: previous, instruction: instruction)
                    try check(ticket)
                    try await mail.insert(body, into: address)
                    writtenDraft = (address, body)
                    lastDesktopText = body
                    lastDraft = body
                    ui.completed = previous == nil ? "Reply drafted in Safari" : "Draft revised in Safari"
                    speak(previous == nil ? "The reply is drafted in Safari." : "I updated the draft.")
                }
                try check(ticket)
                mailCommand = nil
                markBoundary()
                ui.log(ui.completed)
                ui.status = "Listening"
            } catch {
                if !stopped && ticket == revision.number && !Task.isCancelled {
                    mailCommand = nil
                    ui.status = error.localizedDescription
                    ui.log(ui.status)
                }
            }
        }
    }
    private func openIfRequired(_ new: Goal) -> Bool {
        if chrome.opened { return true }
        guard new.query != nil || new.steps.first == .launch else {
            ui.status = "Try “Open Chrome” or “Search for…”"
            return false
        }
        do {
            ui.status = "Opening Chrome…"
            try chrome.open()
            ui.accessibilityNeeded = false
            ui.log("Opened a new Chrome window")
            return true
        } catch {
            ui.accessibilityNeeded = !AXIsProcessTrusted()
            ui.status = error.localizedDescription
            ui.log(ui.status)
            ui.paused = true
            baseline = buffer.text.cleaned
            goal = new
            done = []
            return false
        }
    }
    private func schedule() {
        guard !stopped, !ui.paused, done.count < goal.steps.count else {
            if !ui.paused { ui.status = "Listening" }
            return
        }
        let ticket = revision.number
        work = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == revision.number { work = nil } }
            do {
                while done.count < goal.steps.count {
                    try check(ticket)
                    let step = goal.steps[done.count]
                    switch step {
                    case .launch: break
                    case .search where goal.hasBoundary: break
                    case .search:
                        while Date().timeIntervalSince(max(lastVoice, lastText)) < (speechActive ? 1.20 : 0.65) && !goal.hasBoundary {
                            try await Task.sleep(for: .milliseconds(50))
                        }
                    default:
                        while done.count + 1 == goal.steps.count && Date().timeIntervalSince(max(lastVoice, lastText)) < 0.32 {
                            try await Task.sleep(for: .milliseconds(40))
                        }
                    }
                    try check(ticket)
                    let start = Date()
                    if pending?.step != step { pending = nil }
                    try await perform(step, ticket)
                    try check(ticket)
                    done.append(step)
                    switch step {
                    case .launch: ui.completed = "Chrome opened"
                    case .search: ui.completed = "Search loaded"
                    case .result(let n): ui.completed = "Opened result \(n)"
                    case .follow: ui.completed = "Page opened"
                    case .reveal: ui.completed = "Text in view"
                    case .scroll(let d): ui.completed = d > 0 ? "Scrolled up" : "Scrolled down"
                    case .back: ui.completed = "Back on previous page"
                    }
                    ui.log("\(step) · \(Int(Date().timeIntervalSince(start)*1000)) ms")
                }
                ui.status = goal.incomplete ? "Listening for the rest…" : "Listening"
            } catch {
                if !stopped && ticket == revision.number && !Task.isCancelled {
                    ui.status = error is CancellationError ? "Page changed. Please repeat that." : error.localizedDescription
                    ui.log(ui.status)
                    speak("Could you clarify that?")
                }
            }
        }
    }
    private func check(_ ticket: Int) throws {
        try Task.checkCancellation()
        if stopped || ui.paused || ticket != revision.number { throw CancellationError() }
    }
    private func perform(_ step: Move, _ ticket: Int) async throws {
        if let outstanding = pending {
            try await verify(outstanding, ticket)
            // A reveal can still require another hop through a documentation directory.
            guard case .reveal = step else { return }
        }
        switch step {
        case .launch: break
        case .back:
            let old = try chrome.current()
            ui.status = "Going back…"
            try chrome.back()
            try await verify((step, old, nil), ticket)
        case .scroll(let d):
            ui.status = d < 0 ? "Scrolling down…" : "Scrolling up…"
            try await chrome.scroll(d)
        case .search(let q):
            let old = try chrome.current()
            try check(ticket)
            ui.status = "Searching for " + q
            let query = goal.steps.contains(.follow(q)) ? Navigation.namedQuery(q) : q
            try chrome.navigate(Navigation.searchURL(query), from: old)
            try await verify((.search(q), old, nil), ticket, query: query)
        case .result(let n):
            guard let query = lastSearch else { throw LiveError("Search first, then choose a result.") }
            if !matchesSearch(try chrome.current(), query) {
                guard goal.corrected else { throw LiveError("Go back to the results first.") }
                let old = try chrome.current()
                try chrome.navigate(Navigation.searchURL(query), from: old)
                try await verify((.search(query), old, nil), ticket)
            }
            let page = try await loaded(ticket, search: query)
            let links = Navigation.organic(page.items)
            guard links.indices.contains(n - 1) else { throw LiveError("I couldn’t verify result \(n).") }
            try await select(links[n - 1], page, ticket)
        case .follow(let target), .reveal(let target):
            let reveal: Bool
            if case .reveal = step { reveal = true } else { reveal = false }
            try await locate(target, reveal: reveal, ticket: ticket)
        }
    }
    private func matchesSearch(_ url: String, _ query: String) -> Bool {
        guard Navigation.isSearch(url), let c = URLComponents(string: url.replacingOccurrences(of: "+", with: "%20"))
        else { return false }
        return c.queryItems?.first(where: { $0.name == "q" })?.value?.cleaned == query.cleaned
    }

    // A dispatched navigation is not complete until the controlled tab confirms it.
    // A pause preserves the receipt so resume cannot send the same click twice.
    private func verify(_ action: (step: Move, from: String, host: String?), _ ticket: Int, query: String? = nil) async throws {
        pending = action
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            try check(ticket)
            let url = try chrome.current()
            let moved: Bool
            switch action.step {
            case .search(let q):
                let term = query ?? (goal.steps.contains(.follow(q)) ? Navigation.namedQuery(q) : q)
                moved = matchesSearch(url, term)
                if moved { lastSearch = term }
            case .back:
                moved = url != action.from && (history.last.map { $0 == url || ($0.hasPrefix("chrome://newtab") && url.hasPrefix("chrome://newtab")) } ?? true)
            default:
                moved = url != action.from && !Navigation.wrappedResult(url) && Navigation.allowed(url)
                    && (action.host.map { Navigation.sameSite($0, URL(string: url)?.host ?? "") } ?? true)
            }
            if moved, try !chrome.loading(), try chrome.current() == url {
                try check(ticket)
                if action.step == .back { _ = history.popLast() }
                else if action.from != url {
                    history.append(action.from)
                    if history.count > 40 { history.removeFirst() }
                }
                pending = nil
                ui.log("Verified · " + (URL(string: url)?.host ?? "previous page"))
                return
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        pending = nil
        throw LiveError(action.step == .back ? "Chrome didn’t return to the previous page." : "Chrome didn’t reach the expected page.")
    }

    private func loaded(_ ticket: Int, search: String? = nil) async throws -> Page {
        ui.status = "Reading the page…"
        let deadline = ContinuousClock.now + .seconds(8)
        var attempts = 0
        while ContinuousClock.now < deadline {
            try check(ticket)
            let url = try chrome.current()
            if let search, !matchesSearch(url, search) { throw LiveError("The search page changed.") }
            let page = try await chrome.page(until: deadline)
            try check(ticket)
            guard page.url == url, try chrome.current() == url else { throw LiveError("Page changed while reading.") }
            if !page.items.isEmpty {
                if !Navigation.isSearch(url) || !Navigation.organic(page.items).isEmpty { return page }
                if page.items.contains(where: { $0.title.cleaned.matches("unusual traffic|before you continue to google|not a robot") }) {
                    throw LiveError("Google needs you to check this page.")
                }
                if attempts >= 2 { throw LiveError("Google didn’t show any verifiable web results.") }
            }
            attempts += 1
            try await Task.sleep(for: .milliseconds(min(180 * attempts, 650)))
        }
        throw LiveError("Chrome didn’t provide readable page content in 8 seconds.")
    }

    private func select(_ item: Candidate, _ page: Page, _ ticket: Int) async throws {
        try check(ticket)
        guard revision.accepts(ticket, expected: page.url, actual: try chrome.current()) else {
            throw LiveError("The page changed before selection.")
        }
        ui.status = (item.url == nil ? "Showing " : "Opening ") + String(item.title.prefix(55))
        try chrome.choose(item, on: page)
        if let destination = item.destination {
            let host = item.sourceHost ?? URL(string: destination)?.host
            try await verify((goal.steps[done.count], page.url, host), ticket)
        } else {
            try await chrome.bringIntoView(item, on: page)
            try check(ticket)
            ui.log("Revealed · " + String(item.title.prefix(65)))
            return
        }
        ui.log("Selected · " + String(item.title.prefix(65)))
    }
    private func locate(_ target: String, reveal: Bool, ticket: Int) async throws {
        var seen = Set<String>()
        for _ in 0..<5 {
            try check(ticket)
            let onSearch = Navigation.isSearch(try chrome.current())
            let page = try await loaded(ticket, search: target == goal.query && seen.isEmpty && onSearch ? lastSearch : nil)
            guard seen.insert(page.url).inserted else { break }
            let google = Navigation.isSearch(page.url)
            let pool = google ? Ranking.namedResults(target, items: page.items) : page.items
            let candidates = Ranking.options(target, page: pool, reveal: reveal, seen: seen)
            guard !candidates.isEmpty else { break }
            var choice = 0
            if google, let direct = Ranking.preferredResult(target, items: candidates),
                let index = candidates.firstIndex(of: direct) {
                choice = index
            } else if reveal, let direct = Ranking.documentationStep(target, candidates),
                let index = candidates.firstIndex(of: direct)
            {
                choice = index
            } else if !Ranking.exact(target, candidates[0]) {
                ui.status = "Looking for " + target
                if !brain.ready { await warm?.value }
                try check(ticket)
                var index = try await brain.choose(target, items: candidates)
                try check(ticket)
                if index == nil, let frame = await chrome.image() {
                    try check(ticket)
                    ui.log("Checking visible labels with vision")
                    index = try await brain.choose(target, items: candidates, image: frame)
                }
                guard let index else { break }
                choice = index
                ui.log("Poodle chose \(index+1) of \(candidates.count)")
            }
            let item = candidates[choice]
            try await select(item, page, ticket)
            if !reveal || item.url == nil {
                if done.count + 1 == goal.steps.count { speak("Found it.") }
                return
            }
        }
        throw LiveError("Which link or heading should I use?")
    }
}
