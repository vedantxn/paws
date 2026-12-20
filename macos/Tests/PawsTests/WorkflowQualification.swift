import Foundation

/// An offline workflow environment with real production action decisions and
/// operation semantics, but no desktop access. The grader never supplies its
/// expected values to the model. Native execution is tested separately.
struct WorkflowProbe: Decodable {
    struct Page: Decodable {
        let title: String
        let url: String
        let keywords: String
        let body: String
    }
    struct Item: Decodable { let name: String; let body: String }
    struct Seed: Decodable {
        let text: String?
        let cells: [String: String]?
        let pages: [Page]?
        let items: [Item]?
        let chats: [String: String]?
    }
    struct Check: Decodable {
        let app: String
        let field: String
        let expected: String
        let contains: Bool?
        let absent: Bool?
    }
    let id: String
    let category: String
    let instructions: [String]
    let seeds: [String: Seed]
    let checks: [Check]
}

private struct VirtualApp {
    let name: String
    let original: String
    var documents: [String]
    var cells: [String: String]
    let pages: [WorkflowProbe.Page]
    let items: [WorkflowProbe.Item]
    let chats: [String: String]
    var results: [WorkflowProbe.Page] = []
    var page: WorkflowProbe.Page?
    var selection: WorkflowProbe.Item?
    var recipient: String?
    var draft = ""
    var reviewRecipient: String?
    var reviewText: String?
    var display = "0"
    var gridCreated = 0
    var isEditor: Bool { ["TextEdit", "Pages", "Notes"].contains(name) }
    var isGrid: Bool { name == "Numbers" }
    var document: String { documents.last ?? "" }

    init(name: String, seed: WorkflowProbe.Seed?) {
        self.name = name
        original = seed?.text ?? "Original fixture document. Keep unchanged."
        documents = [original]
        cells = seed?.cells ?? [:]
        pages = seed?.pages ?? []
        items = seed?.items ?? []
        chats = seed?.chats ?? [:]
    }

    func observation() -> AgentObservation {
        var controls: [String] = []
        var text = ""
        var title = name
        if isEditor {
            text = document
            title = documents.count > 1 ? "Untitled \(documents.count-1)" : "Source document"
            controls = ["AXTextArea body value=\(document.prefix(900)) focused", "AXMenuBarItem File"]
        } else if isGrid {
            title = "Worksheet"
            text = "Accessible worksheet: 30 rows, 20 columns. Observed nonempty cells:\n" + cells.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            let facts = OfficeControl.worksheetFacts(cells)
            if !facts.isEmpty { text += "\n" + facts }
            controls = (1...5).flatMap { row in ["A", "B", "C", "D"].map { "AXCell \($0)\(row) \(cells["\($0)\(row)"] ?? "")" } }
        } else if name == "Calculator" {
            text = "Display: \(display)"
            controls = (0...9).map { "AXButton \($0)" } + ["AXButton +", "AXButton −", "AXButton ×", "AXButton ÷", "AXButton Equals", "AXButton Clear"]
        } else if name == "Safari" {
            title = page?.title ?? (results.isEmpty ? "Start Page" : "Google Search")
            text = page.map { "Current location: \($0.url)\n\($0.body)" } ?? results.map { "\($0.title) \($0.url)" }.joined(separator: "\n")
            controls = ["AXTextField Smart Search"] + results.map { "AXLink \($0.title) \($0.url)" }
        } else if name == "WhatsApp" {
            title = recipient ?? "Chats"
            text = recipient.map { "Verified conversation: \($0)\n\(chats[$0] ?? "")\nCompose message: \(draft)" } ?? "Choose contact. Contacts: " + chats.keys.sorted().joined(separator: ", ")
            controls = ["AXButton New Chat", "AXTextField Search"] + chats.keys.sorted().map { "AXRow \($0)" }
            if recipient != nil { controls.append("AXTextArea ChatBar_ComposerTextView value=\(draft) focused") }
        } else {
            title = selection?.name ?? name
            text = selection?.body ?? items.map { "\($0.name): \($0.body)" }.joined(separator: "\n")
            controls = items.map { "AXRow \($0.name)" }
        }
        return AgentObservation(app: name, window: title, content: text,
            controls: controls.enumerated().map { "\($0.offset+1): \($0.element)" }, image: nil, worksheet: isGrid)
    }

    mutating func writeGrid(address: String, text: String) throws {
        guard let start = OfficeControl.address(address), start.row < 100, start.column < 26 else { throw LiveError("Unavailable worksheet address.") }
        let matrix = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        guard start.row + matrix.count <= 100, matrix.allSatisfy({ start.column + $0.count <= 26 }) else { throw LiveError("Grid range exceeds bounds.") }
        for (r, row) in matrix.enumerated() {
            for (c, item) in row.enumerated() {
                let col = Character(UnicodeScalar(65 + start.column+c)!)
                cells["\(col)\(start.row+r+1)"] = String(item)
            }
        }
    }
}

private struct VirtualDesktop {
    private(set) var apps: [String: VirtualApp]
    private(set) var selected: String?
    init(seeds: [String: WorkflowProbe.Seed]) {
        apps = Dictionary(uniqueKeysWithValues: ["TextEdit", "Pages", "Notes", "Numbers", "Calculator", "Safari", "Finder", "Calendar", "Preview", "WhatsApp"].map { ($0, VirtualApp(name: $0, seed: seeds[$0])) })
    }
    var observation: AgentObservation {
        selected.flatMap { apps[$0]?.observation() } ?? AgentObservation(app: "No selected app", window: "", content: "Open an installed application to begin.", controls: [], image: nil)
    }
    var editor: String? { selected.flatMap { apps[$0] }.flatMap { $0.isEditor ? $0.document : nil } }
    var chat: (recipient: String, messages: String, draft: String)? {
        guard selected == "WhatsApp", let app = apps["WhatsApp"], let recipient = app.recipient else { return nil }
        return (recipient, app.chats[recipient] ?? "", app.draft)
    }

    mutating func execute(_ action: AgentDecision) throws -> String {
        if action.op == .open {
            guard apps[action.target] != nil else { throw LiveError("Application is outside the replay environment.") }
            selected = action.target
            return "Foreground application verified: \(action.target)"
        }
        guard let name = selected, var app = apps[name] else { throw LiveError("No selected application.") }
        defer { apps[name] = app }
        switch action.op {
        case .newDocument:
            if app.isEditor {
                app.documents.append(action.text)
                return action.text.isEmpty ? "Verified new document: blank document created." : "Verified new document contains the requested text: \(action.text)"
            }
            if app.isGrid {
                app.gridCreated += 1
                app.cells = [:]
                if !action.text.isEmpty { try app.writeGrid(address: "A1", text: action.text) }
                return action.text.isEmpty ? "Verified new document: blank worksheet created." : "Verified new document with worksheet data at A1: \(action.text)"
            }
        case .type:
            if app.isEditor && action.target == "1" && !action.text.isEmpty {
                app.documents[app.documents.count-1] = action.text
                return "Verified editable field now contains the requested text: \(action.text)"
            }
            if name == "Safari" && action.target == "1" {
                let terms = Set(action.text.cleaned.split(separator: " ").map(String.init))
                app.page = nil
                app.results = app.pages.filter { !terms.isDisjoint(with: Set($0.keywords.cleaned.split(separator: " ").map(String.init))) }
                return "Browser search verified: \(action.text)"
            }
        case .gridWrite:
            if app.isGrid {
                try app.writeGrid(address: action.target, text: action.text)
                return "Verified worksheet cells starting at \(action.target): \(action.text)"
            }
        case .navigate:
            if name == "Safari" {
                if action.target == "search" {
                    let terms = Set(action.text.cleaned.split(separator: " ").map(String.init))
                    app.page = nil
                    app.results = app.pages.filter { !terms.isDisjoint(with: Set($0.keywords.cleaned.split(separator: " ").map(String.init))) }
                    return "Browser search verified: \(action.text)"
                }
                if let page = app.pages.first(where: { $0.url == action.text }) {
                    app.page = page
                    return "Browser navigation verified: \(page.url)"
                }
            }
        case .click, .select:
            if let index = Int(action.target), index > 0 {
                if name == "Safari", app.results.indices.contains(index-2) {
                    app.page = app.results[index-2]
                    return "Browser navigation verified: \(app.results[index-2].url)"
                }
                if app.items.indices.contains(index-1) {
                    app.selection = app.items[index-1]
                    return "Verified selected control: \(app.items[index-1].name)."
                }
            }
        case .key:
            if name == "Calculator" {
                let spaced = action.target.sub(#"([+*/-])"#, " $1 ").sub("=$")
                if let expression = KeypadExpression(spaced) {
                    app.display = expression.result
                    return "Verified keypad result: \(expression.result)"
                }
            }
            if app.isEditor && action.target == "cmd+n" {
                app.documents.append("")
                return "Verified new document: blank document created."
            }
        case .contact:
            if name == "WhatsApp", let recipient = app.chats.keys.first(where: { WhatsAppCopy.exactContact($0, request: action.text) }) {
                if app.recipient != recipient { app.draft = "" }
                app.reviewRecipient = nil
                app.reviewText = nil
                app.recipient = recipient
                return "Conversation verified: \(recipient)"
            }
        case .draft:
            if name == "WhatsApp", let recipient = app.recipient, !action.text.isEmpty {
                app.draft = action.text
                app.reviewRecipient = nil
                app.reviewText = nil
                return "Verified draft for \(recipient): \(app.draft)"
            }
        case .review:
            if name == "WhatsApp", let recipient = app.recipient, !app.draft.isEmpty {
                app.reviewRecipient = recipient
                app.reviewText = app.draft
                return "Delivery review prepared for \(recipient)."
            }
        default: break
        }
        return "No observed state change after \(action.op.rawValue) \(action.target)."
    }

    mutating func calculate(_ expression: KeypadExpression) throws -> String {
        guard selected == "Calculator" else { throw LiveError("Select the calculator.") }
        apps["Calculator"]?.display = expression.result
        return "Verified keypad result: \(expression.result)"
    }
    mutating func cancelReview() {
        if let selected {
            apps[selected]?.reviewRecipient = nil
            apps[selected]?.reviewText = nil
        }
    }

    func actualValue(_ check: WorkflowProbe.Check) -> String? {
        guard let app = apps[check.app] else { return nil }
        let actual: String?
        switch check.field {
        case "document": actual = app.document
        case "original": actual = app.documents.first
        case "newDocuments": actual = String(app.documents.count-1)
        case "display": actual = app.display
        case "draft": actual = app.draft
        case "recipient": actual = app.recipient
        case "reviewRecipient": actual = app.reviewRecipient
        case "reviewText": actual = app.reviewText
        case "page": actual = app.page?.url
        case "selection": actual = app.selection?.name
        default: actual = app.cells[check.field]
        }
        return actual
    }

    func grade(_ check: WorkflowProbe.Check) -> Bool {
        let actual = actualValue(check)
        if check.absent == true { return actual == nil || actual?.isEmpty == true }
        if check.contains == true { return actual?.localizedCaseInsensitiveContains(check.expected) == true }
        return actual == check.expected
    }
}

struct WorkflowQualificationResult: Encodable {
    let id: String
    let category: String
    let model: String
    let passed: Bool
    let passedChecks: Int
    let totalChecks: Int
    let completedStages: Int
    let totalStages: Int
    let modelCalls: Int
    let seconds: Double
    let status: String
    let failedChecks: [String]
}

@MainActor func qualifyWorkflows(_ model: String) async throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["PAWS_QUALIFICATION_MANIFEST"] else { throw LiveError("Specify PAWS_QUALIFICATION_MANIFEST.") }
    let all = try JSONDecoder().decode([WorkflowProbe].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let requested = env["PAWS_WORKFLOW_CASES"].map { Set($0.split(separator: ",").map(String.init)) }
    let cases = all.filter { requested?.contains($0.id) ?? true }
    let brain = Brain()
    defer { brain.stop() }
    try await brain.start(configuration: qualificationConfiguration(model, env: env))
    let encoder = JSONEncoder()
    var successes = 0
    for task in cases {
        let began = Date()
        var desktop = VirtualDesktop(seeds: task.seeds)
        var memory = AgentMemory()
        var calls = 0
        var stages = 0
        var status = "complete"
        stageLoop: for instruction in task.instructions {
            let named = DesktopApp.matchOpening(instruction.cleaned)
            memory.instruct(instruction, continuing: AgentGuard.isFollowUp(instruction) && named == nil)
            if let (app, _) = named, desktop.selected != app.name {
                memory.remember(desktop.observation)
                do { memory.record(try desktop.execute(AgentDecision(op: .open, target: app.name, text: "", progress: ""))) }
                catch { status = error.localizedDescription; break stageLoop }
            }
            do {
                let view = desktop.observation
                let direct = (named?.1 ?? instruction.cleaned).sub(#"^(?:and|then) "#)
                if AgentGuard.isSendCancellation(instruction) {
                    desktop.cancelReview()
                    memory.cancelDelivery()
                    memory.complete("Delivery review cancelled. Draft kept.")
                } else if let named, named.1.isEmpty {
                    memory.complete("Opened \(named.0.name)")
                } else if let expression = KeypadExpression(direct), desktop.selected == "Calculator" {
                    let result = try desktop.calculate(expression)
                    memory.record(result)
                    memory.complete(result)
                } else if let literal = AgentGuard.literalDocumentRequest(instruction, app: view.app) {
                    let result = try desktop.execute(AgentDecision(op: .newDocument, target: "", text: literal, progress: ""))
                    memory.record(result)
                    if result.hasPrefix("Verified new document contains") { memory.complete(result) }
                } else if memory.requiresNewDocument, AgentGuard.standaloneCreation(instruction, app: view.app) {
                    calls += 1
                    let payload = try await brain.composeArtifact(instruction: instruction, evidence: memory.artifactEvidence, worksheet: view.worksheet)
                    let receipt = try desktop.execute(AgentDecision(op: .newDocument, target: "", text: payload, progress: ""))
                    memory.record(receipt)
                    calls += 1
                    if try await brain.verifyAgent(goal: memory.goal, observation: desktop.observation, receipts: memory.receipts, priorEvidence: memory.artifactEvidence) {
                        memory.complete(receipt)
                    }
                } else if view.app == "WhatsApp", let contact = AgentGuard.contactIntent(instruction) {
                    let result = try desktop.execute(AgentDecision(op: .contact, target: "", text: contact, progress: ""))
                    memory.record(result)
                    if result.hasPrefix("Conversation verified:") { memory.complete(result) }
                } else if view.app == "Safari", let search = AgentGuard.searchIntent(instruction) {
                    let result = try desktop.execute(AgentDecision(op: .navigate, target: "search", text: search.query, progress: ""))
                    memory.record(result)
                    if !search.hasFollowingStep { memory.complete(result) }
                    else if let follow = search.followingStep, follow.matches(#"^(?:open|click|select) "#),
                        !follow.matches(#"\b(?:and then|then|afterward)\b"#) {
                        let links = desktop.observation.controls.enumerated().filter { item in
                            item.element.matches(#"^\d+: AXLink "#)
                        }
                        let titles = links.map { $0.element.sub(#"^\d+: AXLink "#).sub(#" https://.*$"#) }
                        if let index = AgentGuard.exactSearchCandidate(query: search.query, following: follow, titles: titles) {
                            let target = links[index]
                            let receipt = try desktop.execute(AgentDecision(op: .click, target: String(target.offset+1), text: "", progress: ""))
                            memory.record(receipt)
                            if receipt.hasPrefix("Browser navigation verified") { memory.complete(receipt) }
                        }
                    }
                } else if let intent = AgentGuard.controlIntent(instruction) {
                    let matching = view.controls.enumerated().filter { line in
                        let name = line.element.sub(#"^\d+: AX[A-Za-z]+ "#).sub(#" selected$"#).cleaned
                        return intent.names.contains(name)
                    }
                    if matching.count == 1, let target = matching.first {
                        let result = try desktop.execute(AgentDecision(op: intent.operation, target: String(target.offset+1), text: "", progress: ""))
                        memory.record(result)
                        if result.hasPrefix("Verified selected control:") { memory.complete(result) }
                    }
                } else if AgentGuard.isDocumentRevision(instruction), !memory.requiresNewDocument,
                    let source = desktop.editor, !source.isEmpty {
                    calls += 1
                    let revised = try await brain.editDocument(source: source, instruction: instruction,
                        evidence: memory.revisionEvidence(for: instruction))
                    let result = try desktop.execute(AgentDecision(op: .type, target: "1", text: revised, progress: ""))
                    memory.record(result)
                    if result.hasPrefix("Verified editable field") && memory.revisionOnly { memory.complete(result) }
                } else if AgentGuard.readsCurrentState(instruction) && desktop.selected != nil {
                    calls += 1
                    let answer = try await brain.answerVisible(instruction, content: view.content)
                    memory.remember(view)
                    memory.complete(answer)
                }
            } catch { memory.record("Direct operation was unverified: \(error.localizedDescription)") }
            var blocked: [String: [AgentDecision]] = [:]
            for _ in 0..<10 where memory.pending {
                let observation = desktop.observation
                if memory.sendRequested, !memory.requiresDraft, desktop.chat != nil,
                    let review = try? desktop.execute(AgentDecision(op: .review, target: "", text: "", progress: "")),
                    review.hasPrefix("Delivery review prepared") {
                    memory.complete(review)
                    break
                }
                if memory.requiresDraft, let chat = desktop.chat {
                    do {
                        let text: String
                        if let literal = AgentGuard.exactPayload(instruction) { text = literal }
                        else {
                            calls += 1
                            text = try await brain.replyDraft(thread: chat.messages + "\nPreviously observed source data:\n" + memory.previousEvidence, previous: chat.draft.isEmpty ? nil : chat.draft, instruction: instruction, chat: true)
                        }
                        let result = try desktop.execute(AgentDecision(op: .draft, target: "", text: text, progress: ""))
                        memory.record(result)
                        if memory.sendRequested {
                            let review = try desktop.execute(AgentDecision(op: .review, target: "", text: "", progress: ""))
                            memory.complete(review)
                        } else { memory.complete(result) }
                        break
                    } catch { memory.record("Message composition failed: \(error.localizedDescription)") }
                }
                let state = observation.app + "\n" + observation.window + "\n" + observation.content
                let action: AgentDecision
                do {
                    calls += 1
                    action = try await brain.decideAgent(context: memory.context, observation: observation, tentative: false,
                        blocked: blocked[state] ?? [], scope: memory.actionScope(for: observation.app), reviewAllowed: memory.sendRequested)
                } catch { memory.record("Model decision failed: \(error.localizedDescription)"); continue }
                if action.op == .ask { status = "Clarification requested"; break }
                if action.op == .finish {
                    if memory.supportsCompletion(in: observation) {
                        calls += 1
                        if (try? await brain.verifyAgent(goal: memory.goal, observation: observation, receipts: memory.receipts, priorEvidence: memory.previousEvidence)) == true {
                            memory.remember(observation)
                            memory.complete(action.text)
                            break
                        }
                    }
                    memory.record("Proposed outcome unverified")
                    blocked[state, default: []].append(action)
                    continue
                }
                do {
                    if [.open, .navigate].contains(action.op) { memory.remember(observation) }
                    let receipt = try action.op == .calculate
                        ? LocalArithmetic.evaluate(operation: action.target, text: action.text,
                            evidence: memory.goal + "\n" + memory.previousEvidence + "\n" + observation.content + "\n" + memory.receipts.joined(separator: "\n"))
                        : desktop.execute(action)
                    memory.record(receipt)
                    blocked[state, default: []].append(action)
                    if action.op == .review, memory.sendRequested, receipt.hasPrefix("Delivery review prepared") {
                        memory.complete(receipt)
                    } else if receipt.hasPrefix("Verified"), [.type, .newDocument, .gridWrite, .draft].contains(action.op),
                        memory.supportsCompletion(in: desktop.observation) {
                        calls += 1
                        if (try? await brain.verifyAgent(goal: memory.goal, observation: desktop.observation, receipts: memory.receipts, priorEvidence: memory.previousEvidence)) == true {
                            memory.remember(desktop.observation)
                            memory.complete(receipt)
                        }
                    }
                } catch {
                    blocked[state, default: []].append(action)
                    memory.record("Action failed: \(error.localizedDescription)")
                }
            }
            if memory.pending { if status == "complete" { status = "Stage action budget reached" }; break stageLoop }
            memory.remember(desktop.observation)
            stages += 1
        }
        let checks = task.checks.filter { desktop.grade($0) }.count
        let failedChecks = task.checks.filter { !desktop.grade($0) }.map { check in
            "\(check.app).\(check.field): expected \(check.expected); actual \(desktop.actualValue(check) ?? "missing")"
        }
        let passed = stages == task.instructions.count && checks == task.checks.count
        if passed { successes += 1 }
        if !passed && status == "complete" { status = "Outcome check failed" }
        if !passed, env["PAWS_WORKFLOW_TRACE"] == "1" {
            print("WORKFLOW_TRACE \(task.id)\n\(memory.context)\nFinal observation:\n\(desktop.observation.content)")
        }
        let result = WorkflowQualificationResult(id: task.id, category: task.category, model: model,
            passed: passed, passedChecks: checks, totalChecks: task.checks.count, completedStages: stages,
            totalStages: task.instructions.count, modelCalls: calls, seconds: Date().timeIntervalSince(began), status: status,
            failedChecks: failedChecks)
        print("WORKFLOW_RESULT " + String(decoding: try encoder.encode(result), as: UTF8.self))
        fflush(nil)
    }
    print("WORKFLOW_SCORE \(model) \(successes)/\(cases.count) · offline environment")
}
