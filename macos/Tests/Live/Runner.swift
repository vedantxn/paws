import AppKit
import ApplicationServices
import Carbon

/// Opt-in integration tests. Only the signed test bundle contains this entry point.
@main @MainActor struct Integration {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                guard #available(macOS 26, *) else { throw LiveError("macOS 26 required") }
                guard CommandLine.arguments.contains("--run-live-trials") else { throw LiveError("Use live-test.sh") }
                try await run()
                log("COMPLETE")
            } catch { log("ERROR \(error)") }
            app.terminate(nil)
        }
        app.run()
    }
    static func log(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
    @available(macOS 26, *)
    static func run() async throws {
        let args = CommandLine.arguments
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow", args.contains("--wait-unlock") {
            log("Waiting for the Mac to unlock")
            let deadline = ContinuousClock.now + .seconds(120)
            while NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow" && .now < deadline {
                try await Task.sleep(for: .milliseconds(400))
            }
        }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow" else {
            throw LiveError("Unlock this Mac to run the app trials.")
        }
        if let fixture = args.firstIndex(of: "--target-binding-fixtures"), args.indices.contains(fixture + 2) {
            try await targetBindingFixtures(primary: URL(fileURLWithPath: args[fixture+1]),
                secondary: URL(fileURLWithPath: args[fixture+2]))
            return
        }
        if args.contains("--worksheet-fixture") {
            try await worksheetFixture()
            return
        }
        if args.contains("--browser-fixture") {
            try await browserFixture()
            return
        }
        if args.contains("--message-fixture") {
            try await messageFixture()
            return
        }
        let acoustic = UserDefaults.standard.bool(forKey: "PawsAcousticTest")
        let recorded = !acoustic && args.contains("--recorded")
        let typedLive = !acoustic && (args.contains("--typed-live") || args.contains("--desktop-soak"))
        let count = args.contains("--smoke") ? 1 : 5
        let selectedModel = args.firstIndex(of: "--model").flatMap { args.dropFirst($0 + 1).first }.flatMap(Brain.Model.init(rawValue:)) ?? .poodle
        let weights = args.firstIndex(of: "--model-file").flatMap { args.dropFirst($0 + 1).first }
        let projector = args.firstIndex(of: "--projector-file").flatMap { args.dropFirst($0 + 1).first }
        let modelLabel = args.firstIndex(of: "--model-label").flatMap { args.dropFirst($0 + 1).first } ?? selectedModel.rawValue
        let ui = acoustic || typedLive ? Live.shared : Live()
        let session: LiveSession
        if acoustic || typedLive {
            ui.toggle(universal: args.contains("--universal-benchmark"))
            for _ in 0..<200 where ui.active && !ui.listening { try await Task.sleep(for: .milliseconds(100)) }
            guard ui.listening, let live = ui.trialSession else {
                ui.stop()
                throw LiveError("Cannot start Live. " + ui.failure)
            }
            session = live
        } else {
            let brain = Brain()
            do {
                if let weights, let projector {
                    try await brain.start(configuration: .init(weights: URL(fileURLWithPath: weights), projection: URL(fileURLWithPath: projector), contextTokens: 6144, nativeVisualActions: args.contains("--gui-native")))
                } else { try await brain.start(model: selectedModel) }
            } catch { brain.stop(); throw error }
            session = LiveSession(ui, brain: brain, universal: args.contains("--universal-benchmark") && !args.contains("--baseline-legacy"))
            if args.contains("--show-pill") {
                ui.showTrial(session, inputLabel: args.contains("--streamed") ? "Streamed speech test" : recorded ? "Prerecorded speech test" : "Text command test")
            } else {
                ui.active = true
                ui.listening = true
            }
        }
        defer {
            if acoustic || typedLive || args.contains("--show-pill") { ui.stop() } else { session.stop() }
        }
        if args.contains("--universal-benchmark") {
            log("PERMISSIONS Accessibility \(AXIsProcessTrusted()) · Screen Recording \(CGPreflightScreenCaptureAccess())")
            try await universalBenchmark(ui: ui, session: session, args: args, model: modelLabel + (args.contains("--baseline-legacy") ? "-legacy" : ""))
            return
        }
        let start = Date()
        let browser = session.chrome
        var passed = 0
        var successes: [Scenario: Int] = [:]
        if acoustic { log("Speaker → microphone → Live") }
        else if recorded { log("Prerecorded speech → Apple Speech → Live") }
        else if typedLive { log("Typed input through Live with microphone active") }
        else { log("Text input, diagnostic only") }
        func command(_ line: String) async throws {
            guard ui.active else { throw LiveError("Session ended.") }
            if browser.opened { _ = try browser.current() }
            if acoustic {
                let speaker = Process()
                speaker.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                speaker.arguments = ["-v", "Samantha", "-r", "150", line]
                try speaker.run()
                while speaker.isRunning {
                    if !ui.active { speaker.terminate(); throw LiveError("Stopped") }
                    try await Task.sleep(for: .milliseconds(75))
                }
                try await Task.sleep(for: .milliseconds(1750))
            } else if recorded {
                let heard = try await prerecordedCommand(line)
                if args.contains("--complex") {
                    log("  Speech recognition: \(heard.cleaned == line.cleaned ? "exact" : "different wording") · \(heard.count) characters")
                } else {
                    log("  Transcribed: \(heard)")
                }
                session.receive(heard, true)
            } else {
                session.submit(line)
            }
            let end = ContinuousClock.now + .seconds(40)
            while session.working && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(120))
            }
            if session.working { throw LiveError("Task timed out.") }
            if !ui.active { throw LiveError("Session stopped.") }
            if browser.opened { _ = try browser.current() }
        }
        if args.contains("--office-report-followup") {
            try await command("Open Numbers.")
            try await session.adoptResearchTestGrid()
            try await command("Analyze the spreadsheet.")
            guard ui.completed == "Worksheet analyzed" else { throw LiveError("Worksheet analysis failed.") }
            try await command("Create a report in Pages about the comparison.")
            guard ui.completed == "Pages report ready", let report = session.trialReport,
                report.contains("687"), report.replacingOccurrences(of: ",", with: "").contains("4333"),
                report.matches(#"[.!?]$"#) else { throw LiveError("The complete Pages report could not be verified. " + ui.status) }
            log("COMPLETE REPORT CONTENT")
            log(report)
            return
        }
        if args.contains("--research-office") || args.contains("--research-long") {
            let extended = args.contains("--research-long")
            let shortSequence = [
                "Open Safari and search for NASA Mars orbital period in Earth days.",
                "Read the Mars orbital period in days from the search results.",
                "Open the first result and summarize the Mars orbital period in days.",
                "Open Numbers and create a blank spreadsheet.",
                "Set cell A1 to planet." ,
                "Set cell B1 to orbital days.",
                "Add the Mars research result to cell A2.",
                "Open Safari and search for NASA Jupiter orbital period in Earth days.",
                "Read the Jupiter orbital period in days from the search results.",
                "Open the first result and summarize the Jupiter orbital period in days.",
                "Open Numbers and add the Jupiter research result to cell A3.",
                "Analyze the spreadsheet.",
                "Create a report in Pages about the comparison.",
                "Prepare to email the report, actually open WhatsApp and find my self chat."
            ]
            let extendedSequence = [
                "Open Safari and search for NASA Mercury orbital period in Earth days.",
                "Read the Mercury orbital period in days from the search results.",
                "Open the first result and summarize the Mercury orbital period in days.",
                "Open Numbers and create a blank spreadsheet.",
                "Set cell A1 to planet.",
                "Set cell B1 to orbital days.",
                "Set column C row one to classification.",
                "Add the Mercury research result to cell A2.",
                "Set column C row two to rocky planet.",
                "Open Safari and search for NASA Venus orbital period in Earth days.",
                "Read the Venus orbital period in days from the search results.",
                "Open the first result and summarize the Venus orbital period in days.",
                "Open Numbers and add the Venus research result to cell A3.",
                "Set column C row three to rocky planet.",
                "Open Safari and search for NASA Mars orbital period in Earth days.",
                "Read the Mars orbital period in days from the search results.",
                "Open the first result and summarize the Mars orbital period in days.",
                "Open Numbers and add the Mars research result to cell A4.",
                "Set column C row four to rocky planet.",
                "Open Safari and search for NASA Jupiter orbital period in Earth days.",
                "Read the Jupiter orbital period in days from the search results.",
                "Open the first result and summarize the Jupiter orbital period in days.",
                "Open Numbers and add the Jupiter research result to cell A5.",
                "Set column C row five to gas giant.",
                "Open Safari and search for NASA Saturn orbital period in Earth days.",
                "Read the Saturn orbital period in days from the search results.",
                "Open the first result and summarize the Saturn orbital period in days.",
                "Open Numbers and add the Saturn research result to cell A6.",
                "Set column C row six to gas giant.",
                "Change cell B1 to Earth days.",
                "Analyze the spreadsheet to find the mean, median, and which planets are above the mean. Explain why the mean exceeds the median.",
                "Create a report in Pages about all five planets including the mean, median, and why the mean is higher.",
                "Prepare to email the report, actually open WhatsApp and find my self chat."
            ]
            let sequence = extended ? extendedSequence : shortSequence
            var overlaps = 0
            for line in sequence {
                let heard = try await prerecordedCommand(line)
                if ui.paused {
                    log("Paused before next utterance · \(ui.status)")
                    break
                }
                if session.working { overlaps += 1 }
                log("SPOKEN \(heard) · previous action running: \(session.working)")
                session.receive(heard, true)
                try await Task.sleep(for: .milliseconds(900))
                if ui.paused {
                    log("Paused · \(ui.status)")
                    break
                }
            }
            let deadline = ContinuousClock.now + .seconds(extended ? 300 : 120)
            while session.working && .now < deadline { try await Task.sleep(for: .milliseconds(150)) }
            log("OVERLAPPING SPOKEN INSTRUCTIONS \(overlaps)/\(sequence.count)")
            log("Worksheet verified Mars: \(session.trialWorksheet.localizedCaseInsensitiveContains("mars")) Jupiter: \(session.trialWorksheet.localizedCaseInsensitiveContains("jupiter"))")
            log("Pages report verified: \(session.trialReport?.isEmpty == false)")
            log("Last result \(ui.completed) · \(ui.status)")
            for event in ui.events.reversed() where !event.contains("Command updated") { log(event) }
            func value(for planet: String) -> Double? {
                session.trialWorksheet.split(separator: "\n").compactMap { line -> Double? in
                    let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                    guard columns.count >= 2, columns[0].localizedCaseInsensitiveContains(planet) else { return nil }
                    return Double(columns[1].replacingOccurrences(of: ",", with: ""))
                }.first
            }
            let mars = value(for: "mars"), jupiter = value(for: "jupiter")
            log("Numerical values verified · Mars \(mars.map(String.init(describing:)) ?? "missing") · Jupiter \(jupiter.map(String.init(describing:)) ?? "missing")")
            if extended {
                let mercury = value(for: "mercury"), venus = value(for: "venus"), saturn = value(for: "saturn")
                log("Extended worksheet evidence:\n\(session.trialWorksheet)")
                guard let mercury, (87...89).contains(mercury), let venus, (224...226).contains(venus),
                    let saturn, (10700...10850).contains(saturn), let mars, let jupiter else {
                    throw LiveError("Five researched rows did not pass independent numerical checks.")
                }
                let rows = session.trialWorksheet.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
                guard rows.count >= 6, rows[0].count >= 3, String(rows[0][0]).cleaned == "planet",
                    String(rows[0][1]).cleaned == "earth days", String(rows[0][2]).cleaned == "classification",
                    (1...5).allSatisfy({ index in rows[index].count >= 3 && String(rows[index][2]).cleaned == (index <= 3 ? "rocky planet" : "gas giant") }) else {
                    throw LiveError("The worksheet classification and header edits were incomplete.")
                }
                let expectedMean = (mercury + venus + mars + jupiter + saturn) / 5
                log("Expected analysis: mean \(expectedMean), median \(mars), above mean Jupiter and Saturn.")
                guard let report = session.trialReport, report.matches(#"[.!?]$"#),
                    ["Mercury", "Venus", "Mars", "Jupiter", "Saturn", "mean", "median"].allSatisfy({ report.localizedCaseInsensitiveContains($0) }) else {
                    throw LiveError("The five-planet report was incomplete.")
                }
                log("Extended report evidence:\n\(report)")
            }
            guard let report = session.trialReport, !report.isEmpty,
                let mars, (680...690).contains(mars), let jupiter, (4300...4350).contains(jupiter),
                let chat = try? await session.whatsapp.conversation(), chat.selfChat else {
                throw LiveError("The research-to-worksheet-to-report workflow is incomplete.")
            }
            if !chat.body.isEmpty {
                try session.adoptWhatsAppTestDraft(chat)
                try await command("Revise the draft to include the report.")
            } else { try await command("Draft a message with the report.") }
            let body = try await session.whatsapp.conversation().body
            guard !body.isEmpty else { throw LiveError("WhatsApp report draft is empty") }
            try await command("Send it.")
            guard let review = ui.sendReview, review.text == body else { throw LiveError("Delivery review not verified") }
            log("WhatsApp report review ready · \(review.recipient) · \(review.text)")
            if args.contains("--review-wait") {
                for _ in 0..<125 where ui.sendReview != nil || session.working { try await Task.sleep(for: .milliseconds(400)) }
            } else { try await command("Cancel send.") }
            return
        }
        if args.contains("--office-basic") {
            try await command("Open Numbers and create a blank spreadsheet.")
            log("Worksheet start · \(ui.status) · \(ui.completed)")
            guard ui.completed == "Spreadsheet ready" else { throw LiveError("Could not create worksheet") }
            for line in ["Set A1 to Planet", "Set B1 to Orbital days", "Set A2 to Mars", "Set B2 to 687", "Set A3 to Jupiter", "Set B3 to 4333"] {
                try await command(line)
                log("\(line) · \(ui.status) · \(ui.completed)")
                guard ui.completed == "Worksheet cell updated" else { throw LiveError("Worksheet entry failed") }
            }
            guard session.trialWorksheet.contains("687"), session.trialWorksheet.contains("4333") else { throw LiveError("Missing worksheet values") }
            try await command("Analyze the spreadsheet.")
            log("Analysis · \(ui.completed)")
            guard ui.completed == "Worksheet analyzed" else { throw LiveError("Worksheet analysis failed") }
            try await command("Create a report in Pages about the comparison.")
            log("Report · \(ui.status) · \(ui.completed)")
            guard ui.completed == "Pages report ready", session.trialReport?.isEmpty == false else { throw LiveError("Report creation failed") }
            return
        }
        if args.contains("--complex") {
            let repeatCount = args.firstIndex(of: "--repeat-complex").flatMap { args.dropFirst($0 + 1).first }.flatMap(Int.init) ?? 1
            var accepted = true
            for pass in 1...max(1, repeatCount) {
                log("REPEAT \(pass)")
                let result = try await complexTrials(ui: ui, session: session, command: command)
                accepted = accepted && result
            }
            guard accepted else { throw LiveError("Complex workflow acceptance threshold missed") }
            return
        }
        if args.contains("--desktop-soak") {
            try await command("Open Finder and open my Documents folder.")
            let initial = try await session.desktop.snapshot()
            guard initial.target.app == .finder, ui.listening else { throw LiveError("Soak startup failed") }
            let began = ContinuousClock.now
            let deadline = began + .seconds(1800)
            var checks = 0
            while .now < deadline {
                guard ui.active, ui.listening, !ui.paused else { throw LiveError("Soak interrupted") }
                _ = try await session.desktop.snapshot()
                if checks % 150 == 0, checks > 0 {
                    try await command("Summarize the visible files.")
                    guard ui.completed == "Finder window read" else { throw LiveError("Soak read failed") }
                }
                if checks % 30 == 0 { log("SOAK active · \(began.duration(to: .now))") }
                checks += 1
                try await Task.sleep(for: .seconds(2))
            }
            log("SOAK completed \(began.duration(to: .now))")
            return
        }
        if args.contains("--progressive-suite") {
            let clips: [(DesktopApp, String)] = [
                (.finder, "Open Finder and open my Downloads folder, actually open my Documents folder, and summarize visible files and put that summary in a new note."),
                (.safari, "Open Safari and search for NASA Mars missions, open the first result and summarize the page and put that summary in a new note."),
                (.whatsapp, "Open WhatsApp and find my self chat, summarize the last few messages and put that summary in a new note."),
                (.finder, "Open Finder and open my Documents folder, actually open my Downloads folder and summarize the visible files and put that summary in a new note."),
                (.safari, "Open Safari and search for how Saturn has rings, open the first result and summarize what is visible and put that summary in a new note.")
            ]
            var early = 0, complete = 0
            for (i, clip) in clips.enumerated() {
                let result = try await progressiveDesktopCommand(ui: ui, session: session, spoken: clip.1, expected: clip.0, offset: Double(i) * 60)
                if result.0 { early += 1 }
                if result.1 { complete += 1 }
                try await Task.sleep(for: .milliseconds(500))
            }
            log("PROGRESSIVE SCORE early \(early)/\(clips.count) · copied \(complete)/\(clips.count)")
            guard early >= 4, complete == clips.count else { throw LiveError("Progressive speech acceptance threshold missed") }
            return
        }
        if args.contains("--progressive-desktop") {
            _ = try await progressiveDesktopCommand(ui: ui, session: session)
            return
        }
        if args.contains("--whatsapp-live") {
            if !acoustic && !recorded {
                session.receive("Open WhatsApp", false)
                for _ in 0..<40 where session.desktop.target?.app != .whatsapp {
                    try await Task.sleep(for: .milliseconds(120))
                }
                guard session.desktop.target?.app == .whatsapp else { throw LiveError("WhatsApp did not open from a partial command.") }
                log("WhatsApp opened before the command was finalized")
                session.receive("Open WhatsApp and find my self chat", true)
                for _ in 0..<100 where session.working { try await Task.sleep(for: .milliseconds(100)) }
            } else {
                try await command("Open WhatsApp and find my self chat.")
            }
            log("Open · \(ui.status) \(ui.completed)")
            let opened = try await session.whatsapp.conversation()
            guard opened.selfChat else { throw LiveError("Select the self-chat in WhatsApp.") }
            let original = opened.messages
            log("Self-chat verified · \(original.count) visible message labels")
            try await command("Summarize the last few messages.")
            guard !ui.answer.isEmpty else { throw LiveError("Read · " + ui.status) }
            log("Read · \(ui.status) \(ui.completed)")
            if opened.body.isEmpty {
                try await command("Draft a message saying Paws is testing local drafts on this Mac today.")
            } else if args.contains("--adopt-test-draft") {
                try session.adoptWhatsAppTestDraft(opened)
            }
            let draft = try await session.whatsapp.conversation()
            guard !draft.body.isEmpty, draft.body != opened.body || args.contains("--adopt-test-draft") else { throw LiveError("Draft · " + ui.status) }
            log("Draft · \(ui.status) \(ui.completed) · \(draft.body.count) characters")
            let revision = draft.body.count > 28 ? "Make it shorter and use just these words: Paws test on this Mac." : "Revise the draft to say: Paws finished testing local drafts on this Mac."
            try await command(revision)
            let revised = try await session.whatsapp.conversation()
            guard !revised.body.isEmpty, revised.body != draft.body, revised.recipient == draft.recipient else {
                throw LiveError("Revision · \(ui.status) \(ui.completed) · \(revised.body.count) characters")
            }
            log("Revision verified · \(revised.body.count) characters · \(ui.completed)")
            try await command("Send it.")
            guard let review = ui.sendReview, review.recipient == revised.recipient, review.text == revised.body else {
                throw LiveError("Review · " + ui.status)
            }
            log("Single-use preview verified against the live recipient and message")
            if args.contains("--review-wait") {
                log("Waiting for your review in the Paws pill · \(review.recipient) · \(review.text)")
                for _ in 0..<125 where ui.sendReview != nil || session.working {
                    try await Task.sleep(for: .milliseconds(400))
                }
                log("Review outcome · \(ui.status) \(ui.completed)")
                return
            }
            try await command("Cancel send.")
            guard ui.sendReview == nil else { throw LiveError("Review did not clear.") }
            ui.confirmSend(review.id)
            let unsent = try await session.whatsapp.conversation()
            guard unsent.body == revised.body, unsent.messages == revised.messages else { throw LiveError("Cancelled review changed the conversation.") }
            log("Cancelled review and stale confirmation left the exact draft unsent")
            try await command("Put that draft in a new TextEdit note.")
            guard ui.completed == "TextEdit note ready", session.desktop.target?.app == .textedit else {
                throw LiveError("Cross-app handoff · " + ui.status)
            }
            log("Verified the draft copied to a new TextEdit document")
            return
        }
        if args.contains("--desktop-surfaces") {
            try await command("Open Safari and search for NASA missions.")
            guard ui.completed == "Safari page opened" else { throw LiveError("Safari search · " + ui.status) }
            log("Safari Google search verified")
            try await command("Open the first result.")
            guard ui.completed == "Safari link opened" else { throw LiveError("Safari result · " + ui.status) }
            log("Safari result verification passed")
            try await command("Go back.")
            guard ui.completed == "Safari went back" else { throw LiveError("Safari Back · " + ui.status) }
            log("Safari Back verified")
            try await command("Open Finder and open my Downloads folder.")
            guard ui.completed == "Finder folder opened" else { throw LiveError("Finder folder · " + ui.status) }
            log("Finder Downloads verified")
            try await command("Create a new note with Paws verified this local note.")
            guard ui.completed == "TextEdit note ready" else { throw LiveError("TextEdit · " + ui.status) }
            log("TextEdit new document verified")
            return
        }
        if args.contains("--safari-mail") {
            guard let index = args.firstIndex(of: "--subject"), let subject = args.dropFirst(index + 1).first, !subject.isEmpty else {
                throw LiveError("The Safari mail test needs the subject of one routine conversation.")
            }
            try await command("Check my Gmail in Safari.")
            if try session.mail.current().thread == nil {
                try await command("Open the Gmail thread about \(subject).")
            }
            let (_, thread) = try session.mail.readThread()
            guard thread.localizedCaseInsensitiveContains(subject) else {
                throw LiveError("The test conversation is not the active Safari tab.")
            }
            log("Verified the selected conversation in Safari")
            let address = try session.mail.current()
            let first: String
            if let index = args.firstIndex(of: "--expected-draft"), let path = args.dropFirst(index + 1).first {
                first = try String(contentsOfFile: path, encoding: .utf8)
                try session.rebindTrialDraft(expected: first)
                try await command("Make it shorter and friendlier. Skip the greeting and closing. Thank them and ask if a recording will be available.")
            } else {
                try await command("Draft a reply asking if a recording will be available.")
                log("Draft status · \(ui.status) \(ui.completed)")
                first = try session.mail.verifyDraft()
                log("INITIAL DRAFT \(first)")
                try await command("Make it shorter and friendlier.")
            }
            log("Revision status · \(ui.status) \(ui.completed)")
            let revised = try session.mail.verifyDraft()
            guard address == (try session.mail.current()), first != revised else {
                throw LiveError("The existing draft did not change.")
            }
            log("REVISED DRAFT \(revised)")
            log("Verified one open draft on the original conversation")
            return
        }
        if args.contains("--longer") {
            try await longerTrials(ui: ui, browser: browser, command: command)
            return
        }
        if args.contains("--more") {
            try await additionalTrials(ui: ui, browser: browser, acoustic: acoustic, command: command)
            return
        }
        for pass in 0..<count {
            for task in Scenario.allCases {
                // Scrolling gets its own long page even if the cats trial failed.
                if task == .scroll, !(try browser.current()).contains("search?q=cats") {
                    try await command("Search for cats.")
                }
                if ui.paused { throw LiveError("Paused. Check Chrome or manual takeover.") }
                let began = Date()
                let marker = ui.events.first
                var observations: [String] {
                    Array(ui.events.prefix { $0 != marker }.reversed())
                }
                var pauseOK = false
                var recognitionOK = true
                for (n, line) in task.commands(pass).enumerated() {
                    try await command(line)
                    recognitionOK = recognitionOK && task.matches(Goal.parse(ui.transcript), utterance: n)
                    if task == .pause && n == 0 {
                        pauseOK = ui.paused && !observations.contains { $0.contains("search(") }
                        if !ui.paused { break }
                    }
                }
                let url = browser.opened ? try browser.current() : ""
                let host = URL(string: url)?.host ?? ""
                let path = URL(string: url)?.path.lowercased() ?? ""
                let steps = observations.filter { $0.contains(" ms") }
                let ok: Bool
                switch task {
                case .install:
                    ok = host == "github.com" && path.hasPrefix("/ggml-org/llama.cpp/")
                        && observations.contains { $0.contains("Revealed") && $0.lowercased().matches("brew|mac") }
                case .saturn:
                    ok = host == "en.wikipedia.org" && path == "/wiki/rings_of_saturn"
                case .missions:
                    ok = Navigation.sameSite(host, "nasa.gov") && path.contains("mission")
                case .cats:
                    ok = Navigation.isSearch(url) && url.contains("q=cats")
                        && steps.contains { $0.contains("result(1)") } && steps.last?.contains("back") == true
                case .scroll:
                    ok = steps.filter { $0.contains("scroll(") }.count == 2
                        && steps.first?.contains("scroll(-1)") == true && steps.last?.contains("scroll(1)") == true
                case .pause:
                    ok = pauseOK && !ui.paused && Navigation.isSearch(url) && url.contains("q=whales")
                        && steps.filter { $0.contains("search(") }.count == 1
                }
                let success = ok && ui.status == "Listening"
                if success {
                    passed += 1
                    successes[task, default: 0] += 1
                }
                let ms = Int(Date().timeIntervalSince(began) * 1000)
                let times = steps.compactMap { $0.components(separatedBy: " · ").last }.joined(separator: ", ")
                log("\(pass+1) \(task.rawValue) \(success ? "PASS" : "FAIL") speech=\(recognitionOK) \(ms)ms [\(times)] host=\(host) status=\(ui.status)")
            }
        }
        log("Score \(passed)/\(count * Scenario.allCases.count)")
        if args.contains("--soak") {
            while ui.active && Date().timeIntervalSince(start) < 1800 {
                _ = try browser.current()
                try await Task.sleep(for: .seconds(2))
            }
            guard ui.active && (!acoustic || ui.listening) else { throw LiveError("Session ended during stability check") }
            log("Live stayed on for \(Int(Date().timeIntervalSince(start))) seconds")
        }
        let minimum = count == 1 ? 1 : 4
        if passed < (count == 1 ? 6 : 27) || Scenario.allCases.contains(where: { successes[$0, default: 0] < minimum }) {
            throw LiveError("Acceptance threshold missed")
        }
    }
}
