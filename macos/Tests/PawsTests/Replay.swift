import Foundation

func replay() {
    var transcript = SpeechBuffer()
    transcript.update("Open", final: false)
    transcript.update("Open Chrome", final: false)
    precondition(Goal.parse(transcript.text).steps == [.launch])
    transcript.update("Open Chrome and search for flights to Paris.", final: true)
    precondition(Goal.parse(transcript.text).query == "flights to paris")
    transcript.update("actually", final: false)
    precondition(Goal.parse(transcript.text).held)
    transcript.update("actually Rome and open the second result", final: false)
    let g = Goal.parse(transcript.text)
    precondition(g.steps == [.search("flights to rome"), .result(2)])
    precondition(g.hasBoundary)
    precondition(
        Goal.parse(transcript.text + " wait, the first one instead").steps == [
            .search("flights to rome"), .result(1),
        ])
    precondition(Goal.parse("actually Berlin", previous: g).steps == [.search("flights to berlin")])
    precondition(Goal.parse("actually the third one", previous: g).steps == [.search("flights to rome"), .result(3)])
}
func repo() {
    let g = Goal.parse(
        "Find The GitHub repo for llama.CPP go to the Redmi actually show me the Mac install instructions")
    precondition(
        g.steps == [
            .search("github repo for llama.cpp"), .follow("github repo for llama.cpp"),
            .reveal("mac install instructions"),
        ])
}
func controls() {
    precondition(DesktopGoal.parse("Open my Downloads folder, actually open my Documents folder", active: .finder, drafting: false)?.steps ==
        [.interface(.finder, "open my documents folder")])
    precondition(DesktopGoal.parse("Copy that summary into a new text headed note", active: .finder, drafting: false)?.steps == [.copyNote(.summary)])
    if let calc = DesktopApp.allCases.first(where: { $0.bundle == "com.apple.calculator" }) {
        precondition(DesktopGoal.parse("Open Calculator and calculate 1847 times 29", active: .finder, drafting: false)?.steps ==
            [.open(calc), .interface(calc, "calculate 1847 times 29")])
    }
    precondition(DesktopGoal.parse("Open WhatsApp", active: nil, drafting: false)?.steps == [.open(.whatsapp)])
    precondition(DesktopGoal.parse("Open WhatsApp and find my self chat and summarize the latest messages.", active: nil, drafting: false)?.steps ==
        [.open(.whatsapp), .chat("self chat"), .read("summarize the latest messages")])
    precondition(DesktopGoal.parse("Open WhatsApp and find Alex actually find my self chat.", active: nil, drafting: false)?.steps ==
        [.open(.whatsapp), .chat("self chat")])
    precondition(DesktopGoal.parse("Send it", active: .whatsapp, drafting: true)?.steps == [.reviewSend])
    precondition(DesktopGoal.parse("Draft a reply and send it", active: .whatsapp, drafting: true)?.steps.contains(.reviewSend) != true)
    precondition(DesktopGoal.parse("Send a reply to Alex", active: .whatsapp, drafting: true) == nil)
    precondition(DesktopGoal.parse("Put that draft in a new TextEdit note", active: .whatsapp, drafting: true)?.steps == [.copyNote(.draft)])
    if let numbers = DesktopApp.allCases.first(where: { $0.bundle == "com.apple.iWork.Numbers" }) {
        precondition(DesktopGoal.parse("Set SLC2 to rocky planet", active: numbers, drafting: false)?.steps == [.gridSet("c2", "rocky planet")])
        precondition(DesktopGoal.parse("Set column C row one to classification", active: numbers, drafting: false)?.steps == [.gridSet("c1", "classification")])
        precondition(DesktopGoal.parse("Analyze the spreadsheet to find the mean and median", active: numbers, drafting: false)?.steps == [.gridRead("analyze the spreadsheet to find the mean and median")])
    }
    let numericFacts = OfficeControl.numericFacts("Name\tDays\nA\t10\nB\t20\nC\t30\nD\t40\nE\t100")
    precondition(numericFacts.contains("mean = 40.0; median = 30.0"))
    precondition(numericFacts.contains("Above the mean: E."))
    let observedFacts = OfficeControl.worksheetFacts(["A2":"North", "B2":"17", "A3":"East", "B3":"28", "A4":"West", "B4":"36"])
    precondition(observedFacts.contains("sum=81") && observedFacts.contains("median=28"))
    precondition(observedFacts.contains("minimum=17 at B2 [North]") && observedFacts.contains("maximum=36 at B4 [West]"))
    var memory = AgentMemory()
    memory.instruct("Open the research table")
    memory.record("Verified table opened")
    memory.instruct("Actually use the latest sheet")
    precondition(memory.context.contains("Verified table opened") && memory.context.contains("latest sheet"))
    memory.complete("Latest sheet verified")
    memory.instruct("Write a report")
    precondition(memory.context.contains("Latest sheet verified") && memory.instructions == ["Write a report"])
    var staged = AgentMemory()
    staged.instruct("Open TextEdit and create a new document")
    staged.enqueue(QueuedAgentInstruction(text: "Then open Numbers and create a blank spreadsheet", referencedWindow: nil, referencedDocument: nil))
    staged.enqueue(QueuedAgentInstruction(text: "Then open Pages and create a report", referencedWindow: nil, referencedDocument: nil))
    precondition(staged.goal == "Open TextEdit and create a new document" && staged.requiredDocumentApp == .textedit)
    precondition(staged.dequeue() == nil)
    staged.record("Verified new document: first stage")
    staged.complete("First stage verified")
    let nextStage = staged.dequeue()
    precondition(nextStage?.text == "Then open Numbers and create a blank spreadsheet" && staged.queued.count == 1)
    if let nextStage { staged.instruct(nextStage.text) }
    precondition(staged.requiresNewDocument && staged.instructions == ["Then open Numbers and create a blank spreadsheet"])
    precondition(staged.dequeue() == nil)
    precondition(!AgentGuard.allowedKey("return", focused: "Compose message", app: DesktopApp.whatsapp.bundle))
    precondition(!AgentGuard.allowedKey("cmd+return", focused: "Reply", app: "com.apple.Safari"))
    precondition(AgentGuard.dangerous("Send message"))
    precondition(AgentGuard.keypadSequence("137+246=", labels: ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]))
    precondition(AgentGuard.keypadSequence("137+246=", labels: (0...9).map { "\($0), button" }))
    precondition(!AgentGuard.keypadSequence("137+246=", labels: ["One", "Two"]))
    let observation = AgentObservation(app: "TextEdit", window: "Untitled", content: "", controls: ["1: AXTextArea body", "2: AXButton Format"], image: nil)
    let catalog = AgentActionCatalog(observation: observation, context: "Write a note", tentative: false)
    precondition(catalog.accepts(.init(op: .type, target: "1", text: "Hello")))
    precondition(!catalog.accepts(.init(op: .type, target: "2", text: "Hello")))
    precondition(!catalog.accepts(.init(op: .click, target: "51", text: "")))
    precondition(!catalog.accepts(.init(op: .review, target: "", text: "")))
    precondition(!AgentActionCatalog(observation: observation, context: "Write a note", tentative: true).accepts(.init(op: .type, target: "1", text: "Hello")))
    let unbound = AgentObservation(app: "No selected app", window: "", content: "", controls: [], image: nil)
    let unboundCatalog = AgentActionCatalog(observation: unbound, context: "Change the briefing time", tentative: false)
    precondition(!unboundCatalog.accepts(.init(op: .key, target: "cmd+a", text: "")))
    precondition(!unboundCatalog.accepts(.init(op: .type, target: "1", text: "Unexpected text")))
    precondition(!unboundCatalog.accepts(.init(op: .scroll, target: "down", text: "")))
    precondition(!unboundCatalog.accepts(.init(op: .finish, target: "", text: "Done")))
    precondition(AgentGuard.restrictedApp(DesktopApp(bundle: "com.cmuxterm.app", name: "cmux")))
    precondition(AgentGuard.restrictedApp(DesktopApp(bundle: "com.apple.Terminal", name: "Terminal")))
    precondition(!AgentGuard.restrictedApp(.textedit))
    precondition(AgentGuard.isFollowUp("Actually, change the start time to 2 PM"))
    precondition(!AgentGuard.requestsCurrentWindow("Open TextEdit and create a document"))
    precondition(AgentGuard.requestsCurrentWindow("Edit this document"))
    precondition(AgentGuard.readsCurrentState("Summarize the currently visible message"))
    precondition(!AgentGuard.readsCurrentState("Summarize this document and then create a report"))
    precondition(AgentGuard.sendDirective("Send it") == true)
    precondition(AgentGuard.sendDirective("Draft a reply and send it") == true)
    precondition(AgentGuard.sendDirective("Draft a reply, do not send it") == false)
    precondition(AgentGuard.sendDirective("Draft a message with the exact text: Please send the file.") == nil)
    var messaging = AgentMemory()
    messaging.instruct("Draft a message with the exact text: Meet at 3 PM.")
    precondition(messaging.requiresDraft && !messaging.sendRequested)
    messaging.record("Verified draft for test: Meet at 3 PM.")
    precondition(!messaging.requiresDraft)
    messaging.instruct("Send it")
    precondition(messaging.sendRequested)
    messaging.instruct("Actually, don't send it.")
    precondition(!messaging.sendRequested)
    let sourceText = "Meeting at noon. Bring a white folder."
    let patches: [DocumentPatch] = [
        .init(op: .replace, old: "noon", text: "2 PM"),
        .init(op: .replace, old: "white", text: "blue"),
        .init(op: .append, old: "", text: " Arrive early.")
    ]
    precondition((try? DocumentPatch.apply(patches, to: sourceText)) == "Meeting at 2 PM. Bring a blue folder. Arrive early.")
    precondition((try? DocumentPatch.apply([.init(op: .replace, old: "aa", text: "b")], to: "aaa")) == nil)
    precondition((try? LocalArithmetic.evaluate(operation: "sum", text: "[17,28,36]", evidence: "North 17, East 28, West 36"))?.hasSuffix("81") == true)
    precondition((try? LocalArithmetic.evaluate(operation: "sum", text: "[17,99]", evidence: "Observed: 17 and 28")) == nil)
    var documentMemory = AgentMemory()
    documentMemory.instruct("Open TextEdit and create a new document containing exactly Hello")
    precondition(documentMemory.requiresNewDocument)
    documentMemory.record("Verified new document contains the requested text: Hello")
    documentMemory.complete("Done")
    documentMemory.instruct("Actually change Hello to Goodbye", continuing: true)
    precondition(!documentMemory.requiresNewDocument && documentMemory.instructions.count == 2)
    let creationCatalog = AgentActionCatalog(observation: observation, context: "Create a new document", tentative: false, scope: .createDocument)
    precondition(!creationCatalog.accepts(.init(op: .type, target: "1", text: "Old window")))
    precondition(creationCatalog.accepts(.init(op: .newDocument, target: "", text: "New window")))
    let typed = "Create a new note with Check the M4 build, then review it tomorrow."
    precondition(DesktopGoal.parse(typed.cleaned, active: nil, drafting: false, original: typed)?.steps ==
        [.newNote("Check the M4 build, then review it tomorrow.")])
    precondition(WhatsAppCopy.exactContact("\u{200e}My notes (You)", request: "myself"))
    precondition(!WhatsAppCopy.exactContact("Alex Morgan", request: "Alex"))
    precondition(MailCommand.parse("Check my Gmail and Safari.", editing: false) == .check)
    precondition(MailCommand.parse("Open the Gmail thread about team lunch.", editing: false) == .open("team lunch"))
    precondition(MailCommand.parse("Draft one reply asking for the recording.", editing: false) == .draft("asking for the recording"))
    precondition(MailCommand.parse("Make it shorter and friendlier.", editing: true) == .revise("make it shorter and friendlier"))
    precondition(MailCommand.parse("Make it shorter and friendlier.", editing: false) == nil)
    precondition(MailCommand.parse("Draft a reply and send it.", editing: false) == nil)
    precondition(GmailAddress(URL(string: "https://mail.google.com.evil.example/mail/u/0/#inbox")!) == nil)
    precondition(GmailAddress(URL(string: "https://mail.google.com/mail/u/0/#inbox")!)?.thread == nil)
    precondition(GmailAddress(URL(string: "https://mail.google.com/mail/u/0/#inbox/FMfcgzQXhCXcGgxBVJztqB")!)?.thread != nil)
    let quote = "On Monday Alex <alex@example.org> wrote:\nCould you share the notes?"
    let originalReply = GmailReplyText("\n\n" + quote)
    let draftedReply = GmailReplyText("I’ll look for the notes.\n\n" + quote)
    precondition(originalReply.authored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    precondition(draftedReply.authored.trimmingCharacters(in: .whitespacesAndNewlines) == "I’ll look for the notes.")
    precondition(originalReply.quote == draftedReply.quote)
    for fragment in ["find the", "search for", "find a", "find a repository for", "scroll", "open the"] {
        precondition(Goal.parse(fragment).steps.isEmpty, fragment)
    }
    var buffer = SpeechBuffer()
    precondition(buffer.update("Find", final: false, range: 0..<0.3))
    precondition(buffer.update("Find the", final: true, range: 0..<0.6))
    precondition(!buffer.update("Find a", final: false, range: 0..<0.4))
    precondition(!buffer.update("Find the", final: true, range: 0..<0.6))
    precondition(buffer.update("GitHub repo for llama cpp", final: false, range: 0.6..<2.8))
    precondition(Goal.parse(buffer.text).query == "github repo for llama.cpp")
    let paused = Goal.parse("Search for whales, wait")
    precondition(paused.pause && paused.query == "whales")
    precondition(Goal.parse("search for birds and scroll down").steps == [.search("birds"), .scroll(-1)])
    precondition(Goal.parse("wait").pause)
    precondition(Goal.parse("continue").resume)
    precondition(Goal.parse("go back and stop").stop)
    precondition(Goal.parse("buy it").unsupported)
    precondition(Goal.parse("open the 2nd result").steps == [.result(2)])
    var revision = Revision()
    let ticket = revision.number
    precondition(!revision.accepts(ticket, expected: "one", actual: "two"))
    revision.advance()
    precondition(!revision.accepts(ticket, expected: "one", actual: "one"))
}
func navigation() {
    for u in [
        "file:///a", "javascript:alert(1)", "https://127.0.0.1", "https://x.com/logout", "https://x.com/buy",
        "https://x.com/file.zip", "https://x.com/%64elete", "https://evil@x.com",
    ] {
        precondition(!Navigation.allowed(u))
    }
    let ok = Candidate(title: "OK", url: "https://example.org/hello", heading: true)
    let redirect = "https://www.google.com/goto?url=CAESk9nZZ947g-abc_Qy88"
    let result = Candidate(title: "Rings of Saturn", url: redirect, heading: true, sourceHost: "en.wikipedia.org")
    let ads = Candidate(title: "Rings", url: redirect, heading: true, sourceHost: "example.org", promoted: true)
    let citation = Candidate(title: "Wikipedia", url: redirect, sourceHost: "en.wikipedia.org")
    let unknown = Candidate(title: "Opaque", url: redirect, heading: true)
    precondition(Navigation.organic([ads, citation, unknown, result, result, ok]) == [result, ok])
    precondition(Navigation.unwrapped("https://www.google.com/url?q=https%3A%2F%2Fexample.org%2Ffoo") == "https://example.org/foo")
    precondition(Navigation.unwrapped("https://www.google.com/url?q=https%3A%2F%2Fexample.org%2Flogin") == nil)
    precondition(!Navigation.wrappedResult(redirect.replacingOccurrences(of: ".com/", with: ".com.evil.org/")))
    precondition(!Navigation.isSearch("https://google.com.evil.org/search?q=cats"))
    precondition(!Navigation.sameSite("en.wikipedia.org", "en.wikipedia.org.evil.com"))
    precondition(
        Navigation.organic([Candidate(title: "Sponsored", url: "https://x.com/", heading: true), ok, ok]) == [ok])
    precondition(Navigation.allowed(Navigation.searchURL("flights to Rome")))
}
@MainActor func localModels() async throws {
    guard ProcessInfo.processInfo.environment["PAWS_TEST_MODELS"] == "1" else { return }
    let voice = Voice()
    let brain = Brain()
    defer {
        voice.stop()
        brain.stop()
    }
    var heard = false
    voice.playback = { heard = $0.count > 2000 }
    try voice.start(
        script: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "woof.py"))
    try await brain.start()
    let invitation = "Hi, we’re hosting a short webinar on Tuesday. Let me know if you have any questions. — Alex"
    let firstDraft = try await brain.replyDraft(thread: invitation, previous: nil,
        instruction: "Thank Alex and ask whether a recording will be available.")
    let updatedDraft = try await brain.replyDraft(thread: invitation, previous: firstDraft,
        instruction: "Rewrite it as a single short, friendly sentence that still asks about the recording.")
    guard firstDraft != updatedDraft && updatedDraft.count < firstDraft.count else { throw LiveError("Draft revision was not shorter") }
    guard updatedDraft.localizedCaseInsensitiveContains("recording") else { throw LiveError("Draft revision lost recording question") }
    print("Passed local Gmail drafting and revision on a sample thread")
    for _ in 0..<50 where !voice.ready { try await Task.sleep(for: .milliseconds(100)) }
    guard voice.ready else { throw LiveError("Woof did not become ready") }
    voice.speak("Switching to Rome.")
    let items = ["Other", "Releases", "Mac installation instructions", "Build"].map { Candidate(title: $0, url: nil) }
    let answer = try await brain.choose("Find Mac installation instructions", items: items)
    guard answer == 2 else { throw LiveError("Poodle selected the wrong candidate") }
    for _ in 0..<50 where !heard { try await Task.sleep(for: .milliseconds(100)) }
    guard heard else { throw LiveError("Woof returned no audio") }
    let icon = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(
            path: "design/icons/marks/02-high-five.png")
    let vision = try await brain.choose(
        "Find the animal paw", items: [Candidate(title: "Paw", url: nil), Candidate(title: "Flag", url: nil)],
        image: Data(contentsOf: icon))
    guard vision == 0 else { throw LiveError("Poodle vision selected the wrong candidate") }
    print("Passed Poodle vision")
    var testAudio = Data()
    voice.playback = { testAudio = $0 }
    voice.speak("Open Chrome and search for flights to Paris, actually Rome, and open the second result.")
    for _ in 0..<80 where testAudio.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    if #available(macOS 26, *) {
        try await speechReplay(testAudio)
        let ui = Live()
        let web = FixtureBrowser()
        web.repository = true
        let session = LiveSession(ui, browser: web, brain: brain, universal: false)
        defer { session.stop() }
        session.receive(
            "Find the GitHub repo for llama.cpp go to the readme actually show me the Mac install instructions", true)
        for _ in 0..<600 where session.working { try await Task.sleep(for: .milliseconds(100)) }
        guard web.revealed == "Homebrew (Mac and Linux)" else {
            throw LiveError("Failed documentation navigation: " + ui.events.reversed().joined(separator: "\n"))
        }
        print("Poodle navigated repository fixtures", web.actions)
        try await scenarioReplays(brain)
    }
}
@MainActor func controllerBenchmark() async throws {
    let probes: [(String, String, [String], Int)] = [
        ("Open Calendar's next month", "Current month December 2026", ["Press Previous Month", "Press Next Month", "Press Today"], 1),
        ("Find the item named notes.pdf", "Downloads: photo.jpg notes.pdf report.txt", ["Select photo.jpg", "Select notes.pdf", "Select report.txt"], 1),
        ("Create a new blank note", "Notes toolbar", ["Press Delete", "Press Search", "Press New Note"], 2),
        ("Choose the second page", "Preview thumbnails pages 1, 2, 3", ["Select page 1", "Select page 2", "Select page 3"], 1),
        ("Close the contact picker", "New chat sheet", ["Press New group", "Press Close", "Press New community"], 1),
        ("Open the Downloads folder", "Finder sidebar", ["Press Documents", "Press Desktop", "Press Downloads"], 2),
    ]
    for model in Brain.Model.allCases {
        let brain = Brain()
        do {
            let started = ContinuousClock.now
            try await brain.start(model: model)
            print("\(model.rawValue) load \(started.duration(to: .now))")
            var passed = 0
            let start = ContinuousClock.now
            for (goal, state, options, expected) in probes {
                let result = try await brain.chooseDesktop(goal: goal, content: state, history: [], options: options, image: nil)
                if result == expected { passed += 1 }
            }
            print("\(model.rawValue) controller choices \(passed)/\(probes.count) · \(start.duration(to: .now))")
        } catch { print("\(model.rawValue) benchmark failed: \(error.localizedDescription)") }
        brain.stop()
        try await Task.sleep(for: .seconds(2))
    }
}

@main struct Replay {
    static func main() async throws {
        if let model = ProcessInfo.processInfo.environment["PAWS_WORKFLOW_MODEL"] {
            try await qualifyWorkflows(model)
            return
        }
        if let model = ProcessInfo.processInfo.environment["PAWS_EDIT_MODEL"] {
            try await qualifyDocumentEdits(model)
            return
        }
        if let model = ProcessInfo.processInfo.environment["PAWS_GROUND_MODEL"] {
            try await qualifyGroundingModel(model)
            return
        }
        if let model = ProcessInfo.processInfo.environment["PAWS_QUALIFY_MODEL"] {
            try await qualifyActionModel(model)
            return
        }
        if ProcessInfo.processInfo.environment["PAWS_TEST_UNIVERSAL_MODEL"] == "1" {
            try await universalModelProbe()
            return
        }
        if ProcessInfo.processInfo.environment["PAWS_TEST_CONTROLLER_MODELS"] == "1" {
            try await controllerBenchmark()
            return
        }
        if #available(macOS 26, *), ProcessInfo.processInfo.environment["PAWS_TEST_ASR"] == "1" {
            try await recognitionTrials()
            return
        }
        if #available(macOS 26, *), ProcessInfo.processInfo.environment["PAWS_STREAM_ASR"] == "1" {
            try await streamingRecognitionTrials()
            return
        }
        replay()
        repo()
        controls()
        navigation()
        print("Passed command and navigation replays")
        if #available(macOS 26, *) {
            try await unboundSessionReplay()
            try await slowPageReplay()
            try await stalePageReplay()
            try await controlReplay()
        }
        try await localModels()
        if ProcessInfo.processInfo.environment["PAWS_TEST_MODELS"] == "1" {
            print("Passed Poodle and Woof inference")
        }
    }
}

@available(macOS 26, *) @MainActor func unboundSessionReplay() async throws {
    let ui = Live()
    let session = LiveSession(ui)
    defer { session.stop() }
    let view = try await UniversalController(session.desktop).observe(goal: "Change an unspecified document")
    precondition(view.snapshot == nil && view.observation.controls.isEmpty && view.observation.image == nil)
    session.submit("Actually change the start time to 2 PM")
    precondition(session.desktop.target == nil && !session.working && ui.status == "Waiting for clarification")
    session.pause()
    session.resume()
    precondition(session.desktop.target == nil && !session.working)
    precondition(LiveSession.canCommitPrefix("Open Calendar.", before: "Then show March"))
    precondition(LiveSession.canCommitPrefix("Open Numbers and create a blank spreadsheet", before: "Then open Safari"))
    precondition(!LiveSession.canCommitPrefix("Open Numbers and put distance in cell", before: "Then open Safari"))
    precondition(!LiveSession.canCommitPrefix("Write exactly first paragraph", before: "Then open Safari"))
    precondition(!LiveSession.canCommitPrefix("Write exactly: First sentence.", before: "Open the blue folder."))
    precondition(LiveSession.canCommitPrefix("Write exactly: First sentence.", before: "Then open Safari"))
    precondition(KeypadExpression("calculate 47+30")?.result == "77")
    precondition(AgentGuard.worksheetLiteralAssignments("Create a spreadsheet with Color in A1 and Count in B1. Fill rows 2 and 3 from the survey.") == ["A1": "Color", "B1": "Count"])
    precondition(AgentGuard.requestedWorksheetRows("Fill rows 2 and 3 from the survey.") == [2, 3])
    precondition(AgentGuard.exactSearchCandidate(query: "Harbor survey results", following: "open the survey results page", titles: ["Harbor survey results", "Visitor information"]) == 0)
    precondition(AgentGuard.exactSearchCandidate(query: "Mercury", following: "open the Venus article", titles: ["Mercury"]) == nil)
    var misrecognizedCreation = AgentMemory()
    misrecognizedCreation.instruct("Open seater editor and create a new document containing exactly: Bring three maps.")
    precondition(misrecognizedCreation.requiresNewDocument && !misrecognizedCreation.actionScope(for: "TextEdit").allows(.type))
    misrecognizedCreation.instruct("Actually, change three to five.", continuing: true)
    precondition(misrecognizedCreation.requiresNewDocument && !misrecognizedCreation.actionScope(for: "TextEdit").allows(.type))
    precondition(!LiveSession.canCommitPrefix("Write exactly.", before: "Open the green box"))
    precondition(!LiveSession.canCommitPrefix("Find flights to Paris.", before: "Actually Rome"))
    let start = ContinuousClock.now
    for _ in 0..<10_000 {
        precondition(!AgentGuard.restrictedApp(.textedit))
        precondition(AgentGuard.restrictedApp(DesktopApp(bundle: "com.cmuxterm.app", name: "cmux")))
    }
    print("Passed unbound correction and manual resume; 20,000 app permission checks in \(start.duration(to: .now))")
}

@MainActor func universalModelProbe() async throws {
    let samples: [(String, AgentObservation, AgentDecision.Operation)] = [
        ("Open Calculator", AgentObservation(app: "No selected app", window: "", content: "", controls: [], image: nil), .open),
        ("Put the words Quarterly notes in the empty document", AgentObservation(app: "TextEdit", window: "Untitled", content: "", controls: ["1: AXTextArea empty focused"], image: nil), .type),
        ("Search the web for NASA Mars facts", AgentObservation(app: "Safari", window: "Start Page", content: "", controls: ["1: AXTextField Smart Search"], image: nil), .navigate),
        ("Open my self chat", AgentObservation(app: "WhatsApp", window: "Chats", content: "", controls: ["1: AXButton New Chat"], image: nil), .contact),
        ("Send the verified draft", AgentObservation(app: "WhatsApp", window: "My notes (You)", content: "Compose message: Hello from the test", controls: [], image: nil), .review)
    ]
    for model in Brain.Model.allCases {
        let brain = Brain()
        do {
            try await brain.start(model: model)
            let start = ContinuousClock.now
            var correct = 0
            for (goal, observation, expected) in samples {
                let decision = try await brain.decideAgent(context: goal, observation: observation, tentative: false)
                if decision.op == expected { correct += 1 }
                print("\(model.rawValue) · \(decision.op.rawValue) \(decision.target) · expected \(expected.rawValue)")
            }
            print("\(model.rawValue) universal action probes \(correct)/\(samples.count) · \(start.duration(to: .now))")
        } catch { print("\(model.rawValue) model probe failed: \(error.localizedDescription)") }
        brain.stop()
    }
}
