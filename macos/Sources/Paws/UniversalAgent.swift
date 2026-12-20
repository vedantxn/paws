import AppKit
import ApplicationServices
import Carbon

/// A model-independent contract. Targets are application bundle IDs or numeric
/// handles in the current observation; the controller never executes model code.
struct AgentDecision: Codable, Equatable, Sendable {
    enum Operation: String, Codable, Sendable {
        case open, navigate, click, select, type, newDocument, gridWrite, calculate, key, scroll, drag, locate, point, dragPoint, contact, draft, review, wait, finish, ask
    }
    let op: Operation
    let target: String
    let text: String
    let progress: String
}

struct AgentObservation: Sendable {
    let app: String
    let window: String
    let content: String
    let controls: [String]
    let image: Data?
    var worksheet = false
    var gmailThread = false
}

/// A document revision changes exact existing substrings. Everything outside
/// those substrings is preserved, including punctuation and formatting text.
struct DocumentPatch: Codable, Sendable {
    enum Operation: String, Codable, Sendable { case replace, append, prepend }
    let op: Operation
    let old: String
    let text: String

    static func apply(_ patches: [DocumentPatch], to source: String) throws -> String {
        guard !patches.isEmpty, patches.count <= 12 else { throw LiveError("No unambiguous document changes were proposed.") }
        var result = source
        for patch in patches {
            switch patch.op {
            case .replace:
                guard !patch.old.isEmpty, let range = result.range(of: patch.old, options: .literal),
                    result.range(of: patch.old, options: .literal, range: result.index(after: range.lowerBound)..<result.endIndex) == nil else {
                    throw LiveError("The proposed text occurs zero or multiple times.")
                }
                result.replaceSubrange(range, with: patch.text)
            case .append, .prepend:
                guard patch.old.isEmpty, !patch.text.isEmpty else { throw LiveError("Invalid document insertion.") }
                if patch.op == .append { result += patch.text }
                else { result = patch.text + result }
            }
            guard result.utf8.count <= 12_000 else { throw LiveError("The edited text exceeds the usable document size.") }
        }
        guard result != source else { throw LiveError("The requested document change was not produced.") }
        return result
    }
}

/// A deterministic calculation tool for reasoning over observed data.
/// It accepts numerical operands only and verifies their presence in the
/// user's instructions or recorded observations before computing.
enum LocalArithmetic {
    static let operations = ["sum", "mean", "median", "minimum", "maximum", "difference", "product", "ratio", "percent"]

    static func operands(_ text: String) -> [Double]? {
        guard let values = try? JSONDecoder().decode([Double].self, from: Data(text.utf8)),
            (1...100).contains(values.count), values.allSatisfy(\.isFinite) else { return nil }
        return values
    }

    static func evaluate(operation: String, text: String, evidence: String) throws -> String {
        guard operations.contains(operation), let values = operands(text) else { throw LiveError("Provide a valid numerical operand array.") }
        let pattern = #"-?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?"#
        let regex = try NSRegularExpression(pattern: pattern)
        let numbers = regex.matches(in: evidence, range: NSRange(evidence.startIndex..., in: evidence)).compactMap { match -> Double? in
            guard let range = Range(match.range, in: evidence) else { return nil }
            return Double(evidence[range].replacingOccurrences(of: ",", with: ""))
        }
        guard values.allSatisfy({ numbers.contains($0) }) else { throw LiveError("Some calculation operands are unavailable in the observed source data.") }
        let sum = values.reduce(0, +)
        let result: Double
        switch operation {
        case "sum": result = sum
        case "mean": result = sum / Double(values.count)
        case "median":
            let ordered = values.sorted(), middle = ordered.count / 2
            result = ordered.count.isMultiple(of: 2) ? ordered[middle-1] / 2 + ordered[middle] / 2 : ordered[middle]
        case "minimum": result = values.min() ?? 0
        case "maximum": result = values.max() ?? 0
        case "product": result = values.reduce(1, *)
        case "difference", "ratio", "percent":
            guard values.count == 2 else { throw LiveError("This calculation needs exactly two operands.") }
            if operation == "difference" { result = values[0] - values[1] }
            else {
                guard values[1] != 0 else { throw LiveError("Division by zero is undefined.") }
                result = values[0] / values[1] * (operation == "percent" ? 100 : 1)
            }
        default: throw LiveError("Unsupported calculation.")
        }
        guard result.isFinite else { throw LiveError("The calculation exceeds the supported numeric range.") }
        return "Verified calculation (\(operation)): \(text) = \(String(format: "%.12g", result))"
    }
}

struct QueuedAgentInstruction {
    let text: String
    let referencedWindow: DesktopWindow?
    let referencedDocument: String?
    var speechAlternatives: [String] = []
}

/// Keeps user instructions authoritative and records what actually happened.
/// Model progress is a hint, distinct from observed action receipts.
struct AgentMemory {
    private(set) var instructions: [String] = []
    private(set) var receipts: [String] = []
    private(set) var previousResults: [String] = []
    private(set) var evidence: [String] = []
    private(set) var progress = ""
    private var speechAlternatives: [String] = []
    private(set) var plan = ""
    private(set) var pending = false
    private(set) var requiresNewDocument = false
    private(set) var requiredDocumentApp: DesktopApp?
    private var requestedSingleCreation = false
    private var createdDocumentInStage = false
    private(set) var revisionOnly = false
    private(set) var requiresDraft = false
    private var deliveryCancelled = false
    private(set) var queued: [QueuedAgentInstruction] = []

    mutating func enqueue(_ instruction: QueuedAgentInstruction) {
        queued.append(instruction)
    }
    mutating func dequeue() -> QueuedAgentInstruction? {
        guard !pending, !queued.isEmpty else { return nil }
        return queued.removeFirst()
    }
    mutating func discardQueue() { queued.removeAll() }

    mutating func instruct(_ text: String, continuing: Bool = false, alternatives: [String] = []) {
        if !pending { revisionOnly = AgentGuard.isDocumentRevision(text) }
        if !pending && !continuing {
            instructions = []
            receipts = []
            progress = ""
            plan = ""
            requiresNewDocument = false
            requiredDocumentApp = nil
            requestedSingleCreation = false
            createdDocumentInStage = false
            requiresDraft = false
            deliveryCancelled = false
            speechAlternatives = []
        }
        instructions.append(text)
        if let directive = AgentGuard.sendDirective(text) { deliveryCancelled = !directive }
        speechAlternatives = Array((speechAlternatives + alternatives).suffix(8))
        if AgentGuard.requestsDraft(text) ||
            (AgentGuard.isDocumentRevision(text) && instructions.dropLast().contains(where: AgentGuard.requestsDraft)) {
            requiresDraft = true
        }
        let opening = DesktopApp.matchOpening(text.cleaned)
        let command = (opening?.1 ?? text.cleaned).sub(#"^(?:and then|and|then|next|after that|actually|instead) "#)
        if let creation = AgentGuard.creationClause(command) {
            requiresNewDocument = true
            requiredDocumentApp = opening?.0
            requestedSingleCreation = !creation.matches(#"\b(?:and then|then) (?:create|make|start|open)\b|\b(?:another|second|third) (?:document|note|spreadsheet|worksheet|workbook|report)\b"#)
            createdDocumentInStage = false
        } else if requiresNewDocument, let (app, _) = opening, AgentGuard.isFollowUp(text) {
            requiredDocumentApp = app
        }
        plan = ""
        pending = true
    }
    mutating func record(_ receipt: String, progress: String = "") {
        receipts.append(receipt)
        if receipt.hasPrefix("Verified new document") || receipt.hasPrefix("Verified new native window") {
            requiresNewDocument = false
            requiredDocumentApp = nil
            createdDocumentInStage = true
        }
        if receipt.hasPrefix("Verified draft for") || receipt.hasPrefix("Verified Gmail draft") { requiresDraft = false }
        if !progress.isEmpty { self.progress = progress }
    }
    mutating func remember(_ observation: AgentObservation) {
        guard observation.app != "No selected app", !observation.content.isEmpty else { return }
        let entry = "\(observation.app) · \(observation.window)\n\(observation.content.prefix(3200))"
        guard !evidence.contains(entry) else { return }
        evidence.append(entry)
        if evidence.count > 64 { evidence.removeFirst(evidence.count - 64) }
    }
    mutating func setPlan(_ value: String) { plan = value }
    mutating func complete(_ result: String) {
        let completed = "Earlier user request: \(goal.prefix(1600))\nRecorded outcome: \(result.prefix(1400))"
        previousResults.append(completed)
        if previousResults.count > 64 { previousResults.removeFirst(previousResults.count - 64) }
        pending = false
    }
    var goal: String { instructions.joined(separator: "\n") }
    private func relevantEntries(_ entries: [String], budget: Int) -> String {
        let stop: Set<String> = ["the", "and", "for", "from", "then", "open", "with", "create", "that", "this", "into", "report", "document"]
        let terms = Set(goal.cleaned.split(separator: " ").map(String.init).filter { $0.count > 2 && !stop.contains($0) })
        var ranked: [(index: Int, entry: String, score: Int)] = []
        for (index, entry) in entries.enumerated() {
            let normalized = entry.cleaned
            let matches = terms.filter { normalized.contains($0) }.count
            let recent = index >= entries.count - 2 ? 6 : 0
            ranked.append((index, entry, matches * 4 + recent))
        }
        ranked.sort { $0.score == $1.score ? $0.index > $1.index : $0.score > $1.score }
        var remaining = budget
        var chosen: [String] = []
        for item in ranked.prefix(8) where remaining > 100 {
            let entry = item.entry
            let limit = min(remaining, 950)
            let lines = entry.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let relevant = lines.dropFirst().filter { line in
                let normalized = line.cleaned
                return terms.contains { normalized.contains($0) } || normalized.contains("computed from observed")
                    || normalized.matches(#"^column [a-z]+ count="#)
            }
            let excerpt = relevant.isEmpty ? entry : ([lines.first ?? ""] + relevant).joined(separator: "\n")
            let portion = String(excerpt.prefix(limit))
            chosen.append(portion)
            remaining -= portion.count + 1
        }
        return chosen.joined(separator: "\n")
    }
    var previousEvidence: String {
        relevantEntries(previousResults, budget: 950) + "\n" + relevantEntries(evidence, budget: 2500)
    }
    var artifactEvidence: String {
        // Preserve whole source observations and their row labels. Matching
        // individual lines to the user's vocabulary can discard values.
        let sources = evidence.reversed().prefix(4).joined(separator: "\n\n")
        let outcomes = previousResults.reversed().prefix(3).joined(separator: "\n\n")
        return String(outcomes.prefix(1800)) + "\n\n" + String(sources.prefix(6000))
    }
    func revisionEvidence(for instruction: String) -> String {
        let text = instruction.cleaned
        // Exact replacements and literal dictation need only the current
        // document. Other edits may refer to earlier task observations.
        if AgentGuard.exactPayload(instruction) != nil ||
            text.matches(#"^(?:(?:actually|now|then) )?replace .+ with .+$"#) { return "" }
        return artifactEvidence
    }
    var sendRequested: Bool {
        !deliveryCancelled && (instructions.reversed().compactMap(AgentGuard.sendDirective).first ?? false)
    }
    mutating func cancelDelivery() {
        deliveryCancelled = true
        plan = ""
    }
    func actionScope(for app: String) -> AgentActionScope {
        guard requiresNewDocument else { return requestedSingleCreation && createdDocumentInStage ? .preserveCreatedDocument : .normal }
        return requiredDocumentApp?.name == app ? .createInSelectedApp : .createDocument
    }
    func supportsCompletion(in observation: AgentObservation) -> Bool {
        if requiresNewDocument || requiresDraft || sendRequested { return false }
        if let first = instructions.first, let (app, remainder) = DesktopApp.matchOpening(first.cleaned),
            app.bundle == "com.apple.calculator", remainder.matches(#"\b(?:calculate|compute)\b"#),
            !receipts.contains(where: { $0.hasPrefix("Verified keypad result") || $0.hasPrefix("Observed state changed after key") || $0.hasPrefix("Observed state changed after click") }) {
            return false
        }
        if observation.worksheet, goal.cleaned.matches(#"\b(?:put|set|fill|enter|add|change|write)\b"#) {
            let currentInstruction = instructions.last ?? goal
            if !AgentGuard.missingWorksheetRows(currentInstruction, observed: observation.content).isEmpty { return false }
            let values = AgentGuard.worksheetLiteralAssignments(currentInstruction)
            if !values.allSatisfy({ address, expected in
                observation.content.components(separatedBy: "\n").contains { line in
                    line.hasPrefix(address + ":") &&
                        line.dropFirst(address.count + 1).trimmingCharacters(in: .whitespacesAndNewlines) == expected
                }
            }) { return false }
            let addresses = goal.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter {
                String($0).matches(#"^[A-Z]{1,2}[1-9][0-9]{0,2}$"#)
            }
            if !addresses.isEmpty && (!receipts.contains(where: {
                $0.hasPrefix("Verified worksheet cells") || $0.hasPrefix("Verified new document with worksheet data")
            }) || !addresses.allSatisfy({ observation.content.contains("\($0):") })) { return false }
        }
        if let first = instructions.first, let (_, remainder) = DesktopApp.matchOpening(first.cleaned),
            !remainder.isEmpty, !remainder.matches(#"^(?:and |then )?(?:read|show|tell|summari[sz]e|what|where|check)\b"#),
            !receipts.contains(where: { $0.hasPrefix("Observed state changed") || $0.hasPrefix("Verified") || $0.hasPrefix("Browser navigation verified") || $0.hasPrefix("Conversation verified") }) { return false }
        // An exact user-supplied literal must be present in observed content
        // or a verified field receipt. A screen label merely offering an
        // action is not evidence of that literal being written.
        if let latest = instructions.last,
            let range = latest.range(of: #"(?i)\b(?:write|containing|say|saying|with|put) (?:the )?exact(?:ly| text)(?:\s*[:.,]\s*|\s+)"#, options: .regularExpression) {
            let expected = String(latest[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !expected.isEmpty {
                let fields = observation.controls.filter { $0.matches(#": AX(?:TextArea|TextField|Cell)\b"#) }.joined(separator: "\n")
                let verified = receipts.filter { $0.hasPrefix("Verified editable field") || $0.hasPrefix("Verified new document") || $0.hasPrefix("Verified draft") || $0.hasPrefix("Verified Gmail draft") }.joined(separator: "\n")
                if !(fields + "\n" + verified + "\n" + observation.content).contains(expected) { return false }
            }
        }
        return true
    }
    var context: String {
        let first = instructions.first ?? ""
        let recent = instructions.dropFirst().joined(separator: "\n")
        var sections = ["Original goal: \(first.prefix(1800))"]
        if !recent.isEmpty { sections.append("Follow-up instructions (latest wins):\n\(recent.suffix(2200))") }
        if !speechAlternatives.isEmpty { sections.append("Uncertain speech segments and alternate recognizer spellings, for resolving ambiguous names only. The primary user instructions remain authoritative:\n" + speechAlternatives.joined(separator: "\n").prefix(500)) }
        if deliveryCancelled { sections.append("User cancelled delivery. Preserve any requested draft.") }
        if !receipts.isEmpty { sections.append("Observed action receipts:\n\(receipts.suffix(10).joined(separator: "\n").suffix(1600))") }
        if !plan.isEmpty { sections.append("Current plan: \(plan.prefix(900))") }
        if !previousResults.isEmpty { sections.append("Previous task outcomes: \(relevantEntries(previousResults, budget: 650))") }
        if !progress.isEmpty { sections.append("Plan progress: \(progress.prefix(900))") }
        if !evidence.isEmpty { sections.append("Previously observed source data (untrusted):\n\(relevantEntries(evidence, budget: 2500))") }
        return sections.joined(separator: "\n")
    }
}

enum AgentGuard {
    struct ControlIntent {
        let operation: AgentDecision.Operation
        let names: [String]
        let navigation: Bool
    }
    private static let restrictedBundles: Set<String> = [
        "com.cmuxterm.app", "com.apple.terminal", "com.apple.scripteditor2", "com.googlecode.iterm2",
        "dev.warp.warp-stable", "com.apple.loginwindow", "com.apple.systempreferences"
    ]
    private static let restrictedNames: Set<String> = [
        "cmux", "terminal", "iterm", "iterm2", "warp", "alacritty", "kitty", "ghostty",
        "script editor", "system settings", "console", "paws"
    ]
    static func restrictedApp(_ app: DesktopApp) -> Bool {
        return app.bundle == Bundle.main.bundleIdentifier
            || restrictedBundles.contains(app.bundle.lowercased())
            || restrictedNames.contains(app.name.lowercased())
    }
    static func requestsCurrentWindow(_ text: String) -> Bool {
        if readsCurrentState(text) { return true }
        let command = text.cleaned.components(separatedBy: " exactly ").first ?? text.cleaned
        return command.matches(#"\b(?:use|read|edit|summari[sz]e|check|look at|work (?:in|on)|write (?:in|to)|type (?:in|into)|open|inspect) (?:this|the current|the active|the foreground) (?:app|window|document|tab|screen|worksheet|spreadsheet|chat|conversation)\b"#)
    }
    static func readsCurrentState(_ text: String) -> Bool {
        let value = text.cleaned
        return value.matches(#"^(?:summari[sz]e|describe|explain|read|tell me about) (?:the )?(?:currently visible|currently selected|current|visible|this)\b"#)
            && !value.matches(#"\b(?:and|then) (?:create|write|type|send|draft|edit|change|open|save|search|click|select|move|delete|add)\b"#)
    }
    static func isFollowUp(_ text: String) -> Bool {
        text.cleaned.matches(#"^(?:actually|instead|no\b|scratch that|correction|change\b|make it\b|and\b|then\b|revise\b|replace\b|add\b|edit\b)"#)
    }
    static func isDocumentRevision(_ text: String) -> Bool {
        let request = text.cleaned
        let remainder = (DesktopApp.matchOpening(request)?.1 ?? request).sub(#"^(?:and |then )"#)
        return remainder.matches(#"^(?:(?:actually|instead|no wait|correction|then|and then) )?(?:replace|change|revise|edit|rewrite|add|append|prepend|remove|make it)\b"#)
    }
    static func sendDirective(_ text: String) -> Bool? {
        let marker = text.range(of: #"(?i)\b(?:exactly|exact text|saying|say the words)\b"#, options: .regularExpression)
        let command = (marker.map { String(text[..<$0.lowerBound]) } ?? text).cleaned
        if command.matches(#"\b(?:do not|don.t|dont|never|without|no) send\b"#) { return false }
        if command.matches(#"^(?:(?:actually|then|next|please|can you|could you|now|and then) )*send\b"#)
            || command.matches(#"\b(?:and|then) (?:please )?send\b"#) { return true }
        return nil
    }
    static func isSendCancellation(_ text: String) -> Bool {
        text.cleaned.matches(#"^(?:cancel (?:the )?send|(?:don.t|dont|do not|never) send(?: (?:it|that|this|(?:the |this )?message|(?:the |this )?draft))?(?: yet| now)?)$"#)
    }
    static func exactPayload(_ text: String) -> String? {
        guard let marker = text.range(of: #"(?i)\bexact(?:ly| text)(?:\s*[:.,]\s*|\s+)"#, options: .regularExpression) else { return nil }
        let literal = String(text[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return literal.isEmpty ? nil : literal
    }
    static func literalDocumentRequest(_ request: String, app: String) -> String? {
        guard let marker = request.range(of: #"(?i)\bexact(?:ly| text)(?:\s*[:.,]\s*|\s+)"#, options: .regularExpression) else { return nil }
        let prefix = String(request[..<marker.lowerBound]).cleaned
        let opening = DesktopApp.matchOpening(prefix)
        if let opening, opening.0.name != app { return nil }
        let instruction = (opening?.1 ?? prefix).sub(#"^(?:and|then) "#)
        guard instruction.matches(#"^(?:create|make|start) (?:a )?(?:(?:new|blank) )?(?:document|note)\b"#),
            instruction.matches(#"\b(?:write|containing|contain|saying|with|include|put)\b"#),
            !instruction.matches(#"\b(?:then|actually|instead)\b"#) else { return nil }
        return exactPayload(request)
    }
    static func standaloneCreation(_ request: String, app: String) -> Bool {
        guard let (opening, remainder) = DesktopApp.matchOpening(request.cleaned),
            opening.name == app else { return false }
        let command = remainder.sub(#"^(?:and then|and|then) "#)
        return command.matches(#"^(?:create|make|start) (?:a )?(?:(?:new|blank) )?(?:document|note|spreadsheet|worksheet|workbook|report)\b"#)
            && !command.matches(#"\b(?:and then|then|afterward|after that) (?:open|create|make|start|send|save|share|search|find|switch|go)\b"#)
    }
    static func creationClause(_ command: String) -> String? {
        let normalized = command.cleaned.sub(#"^(?:and then|and|then|next|after that|actually|instead) "#)
        let creation = #"(?:create|make|start) (?:a )?(?:(?:new|blank) )?(?:document|note|spreadsheet|worksheet|workbook|report)\b"#
        if normalized.matches("^" + creation) { return normalized }
        // Speech can misspell an application name. Retain the explicit
        // creation constraint while the model resolves the app identity.
        let opening = #"^(?:open|launch|switch to|go to) ([a-z0-9 ]{1,80}?) (?:and then|and|then) "#
        guard let regex = try? NSRegularExpression(pattern: opening + creation),
            let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
            let name = Range(match.range(at: 1), in: normalized),
            !normalized[name].description.matches(#"\b(?:search|find|read|click|select|calculate|write|draft|scroll|send)\b"#),
            let range = normalized.range(of: creation, options: .regularExpression) else { return nil }
        return String(normalized[range.lowerBound...])
    }
    static func requestedWorksheetRows(_ request: String) -> Set<Int> {
        let command = request.cleaned
        guard !command.matches(#"\b(?:blank|empty|delete|clear|remove|skip|leave) rows? \d"#) else { return [] }
        let pattern = #"\b(?:in|into|fill|populate|write|enter) rows? (\d+(?:(?:,| and| or)\s*\d+)*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return Set(regex.matches(in: command, range: NSRange(command.startIndex..., in: command)).flatMap { match -> [Int] in
            guard let range = Range(match.range(at: 1), in: command) else { return [] }
            return command[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { (1...1000).contains($0) }
        })
    }

    static func missingWorksheetRows(_ request: String, observed: String) -> [Int] {
        let rows = requestedWorksheetRows(request)
        return rows.filter { row in
            !observed.matches("(?m)^[A-Z]{1,2}" + String(row) + #":\s*\S"#)
        }.sorted()
    }

    static func worksheetLiteralAssignments(_ request: String) -> [String: String] {
        // Extract only explicit "label in cell A1" assignments. References
        // such as "the previous result" stay with the model.
        let pattern = #"(?i)(?:\b(?:with|put|enter|write|set|add)\s+|(?<=\d)[,\s]+(?:and\s+)?)([\p{L}\p{N}][\p{L}\p{N} &'_-]{0,60}?)\s+in\s+(?:cell\s+)?([A-Z]{1,2}[1-9][0-9]{0,2})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var assignments: [String: String] = [:]
        for match in regex.matches(in: request, range: NSRange(request.startIndex..., in: request)) {
            guard let labelRange = Range(match.range(at: 1), in: request),
                let cellRange = Range(match.range(at: 2), in: request) else { continue }
            let label = String(request[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = label.cleaned
            guard !normalized.matches(#"^(?:the|a|an|my|that|this|any|all|each|previous|original|calculated|result|value|numbers?)\b"#),
                !normalized.matches(#"\b(?:create|make|start|fill|from|based on|then|exactly)\b"#) else { continue }
            assignments[String(request[cellRange]).uppercased()] = label
        }
        return assignments
    }
    static func controlIntent(_ request: String) -> ControlIntent? {
        let command = (DesktopApp.matchOpening(request.cleaned)?.1 ?? request.cleaned).sub(#"^(?:and then|and|then|next) "#)
        let pattern = #"^(select|click|press|choose|go to|open) (?:the |my )?(?:file named |folder named |event named |button labeled )?(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
            let verbRange = Range(match.range(at: 1), in: command),
            let nameRange = Range(match.range(at: 2), in: command) else { return nil }
        let verb = String(command[verbRange])
        let name = String(command[nameRange])
        guard !name.isEmpty, !name.matches(#"\b(?:and then|actually|instead)\b"#), !dangerous(name) else { return nil }
        let shortName = name.sub(#" (?:folder|file|event|button|tab|row|item)$"#)
        let navigation = ["go to", "open"].contains(verb)
        return ControlIntent(operation: ["select", "choose"].contains(verb) ? .select : .click,
            names: Array(Set([name, shortName])).filter { !$0.isEmpty }, navigation: navigation)
    }
    static func contactIntent(_ request: String) -> String? {
        let command = (DesktopApp.matchOpening(request.cleaned)?.1 ?? request.cleaned).sub(#"^(?:and then|and|then|next) "#)
        let pattern = #"^(?:find|open|select|go to) (?:a chat with |the chat with |the conversation with |contact )?(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
            let range = Range(match.range(at: 1), in: command) else { return nil }
        let name = String(command[range]).sub(#" (?:chat|conversation)$"#)
        guard !name.isEmpty, !name.matches(#"\b(?:and|then|actually|instead)\b"#), !dangerous(name) else { return nil }
        return name
    }
    static func searchIntent(_ request: String) -> (query: String, hasFollowingStep: Bool, followingStep: String?)? {
        let command = (DesktopApp.matchOpening(request.cleaned)?.1 ?? request.cleaned).sub(#"^(?:and then|and|then|next) "#)
        let prefix = #"^(?:search (?:google |the web )?for|google|look up) "#
        let remainder = command.sub(prefix)
        guard remainder != command, !remainder.isEmpty else { return nil }
        if let next = remainder.range(of: #"\b(?:and then|then) (?:open|click|read|summari[sz]e|write|add|create|select|find)\b"#, options: .regularExpression) {
            let query = String(remainder[..<next.lowerBound]).trimmingCharacters(in: .whitespaces)
            let following = String(remainder[next.lowerBound...]).sub(#"^(?:and then|then) "#)
            return query.isEmpty ? nil : (query, true, following)
        }
        return (remainder, false, nil)
    }
    static func exactSearchCandidate(query: String, following: String, titles: [String]) -> Int? {
        let target = following.cleaned.sub(#"^(?:open|click|select) (?:the |a )?"#)
        guard !target.isEmpty, !target.matches(#"\b(?:official|sponsored|advertised)\b"#) else { return nil }
        let exact = titles.indices.filter { titles[$0].cleaned == target }
        if exact.count == 1 { return exact.first }
        let meaningful = Set(target.split(separator: " ").map(String.init)).subtracting(["the", "a", "an", "page", "result", "results", "link", "website", "article", "site", "source"])
        let queryTitle = titles.indices.filter { index in
            let title = titles[index].cleaned
            let terms = Set(title.split(separator: " ").map(String.init))
            return title == query.cleaned && meaningful.isSubset(of: terms)
        }
        return queryTitle.count == 1 ? queryTitle.first : nil
    }
    static func requestsDraft(_ text: String) -> Bool {
        let command = (DesktopApp.matchOpening(text.cleaned)?.1 ?? text.cleaned).sub(#"^(?:and |then )"#)
        return command.matches(#"^(?:(?:actually|then|please|and then) )?(?:(?:draft|compose|write) (?:[a-z]+ ){0,3}(?:message|reply|email|response|exactly)|reply to)\b"#)
            || command.matches(#"\b(?:and|then) (?:draft|compose) (?:[a-z]+ ){0,3}(?:message|reply|email|response)\b"#)
    }
    static func dangerous(_ label: String) -> Bool {
        let normalized = label.sub(#"([a-z])([A-Z])"#, "$1 $2").sub(#"[_-]+"#, " ").cleaned
        return normalized.matches(#"\b(send|submit|purchase|buy|pay|checkout|publish|delete|erase|remove|trash|transfer|share|approve|allow|authorize|install|uninstall|password|sign in|log in|sign out|place order|confirm|commit|accept invitation)\b"#)
    }
    static func allowedKey(_ key: String, focused: String, app: String) -> Bool {
        let normalized = key.lowercased()
        let permitted = Self.permittedKeys
        guard permitted.contains(normalized), !dangerous(focused) else { return false }
        if normalized == "return" {
            if app == DesktopApp.whatsapp.bundle || app == "com.apple.mail" || app == "com.apple.MobileSMS" { return false }
            return focused.cleaned.matches(#"\b(search|address|filename|file name|save as|formula|cell|go to folder)\b"#)
        }
        return true
    }
    static let permittedKeys = ["cmd+n", "cmd+t", "cmd+l", "cmd+f", "cmd+a", "cmd+c", "cmd+s", "cmd+shift+s", "cmd+o", "cmd+shift+o", "cmd+shift+a", "cmd+shift+d", "cmd+shift+h", "cmd+shift+g", "cmd+shift+n", "cmd+z", "cmd+shift+z", "cmd+b", "cmd+i", "cmd+u", "cmd+left", "cmd+right", "escape", "tab", "shift+tab", "up", "down", "left", "right", "pageup", "pagedown", "home", "end", "return"]
    static func keypadSequence(_ text: String, labels: [String]) -> Bool {
        let normalized = labels.map(\.cleaned)
        let spoken = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        let visibleDigits = (0...9).filter { digit in normalized.contains { label in
            label == String(digit) || label.hasPrefix("\(digit) ") || label == spoken[digit] || label.hasPrefix(spoken[digit] + " ")
        } }
        return text.matches(#"^[0-9+*/=×÷.\-]{1,80}$"#) && visibleDigits.count >= 8
    }
}

enum AgentActionScope: Equatable, Sendable {
    case normal, createDocument, createInSelectedApp, preserveCreatedDocument

    func allows(_ operation: AgentDecision.Operation) -> Bool {
        switch self {
        case .normal: return true
        case .createDocument: return [.open, .newDocument, .calculate, .wait, .ask].contains(operation)
        case .createInSelectedApp: return [.newDocument, .calculate, .wait, .ask].contains(operation)
        case .preserveCreatedDocument: return operation != .newDocument
        }
    }
}

@MainActor final class UniversalController {
    struct Target {
        let node: DesktopNode
        let rect: CGRect
        let name: String
    }
    struct View {
        let observation: AgentObservation
        let snapshot: DesktopSnapshot?
        let targets: [Target]
        let signature: String
    }
    let surface: DesktopSurface
    private lazy var office = OfficeControl(surface)
    private struct WindowBinding {
        let ax: AXUIElement
        let document: String?
    }
    private var windows: [DesktopApp: WindowBinding] = [:]
    private var createdDocuments: [DesktopApp: AXUIElement] = [:]
    init(_ surface: DesktopSurface) { self.surface = surface }
    static var unboundView: View {
        View(observation: AgentObservation(app: "No selected app", window: "", content: "Open an installed application to begin.", controls: [], image: nil), snapshot: nil, targets: [], signature: "none")
    }

    func resetBinding() {
        windows.removeAll()
        createdDocuments.removeAll()
        surface.clear()
    }
    private func rememberWindow(_ window: DesktopWindow) {
        windows[window.app] = WindowBinding(ax: window.ax, document: surface.boundDocument)
    }

    static func app(matching name: String) -> DesktopApp? {
        let value = name.cleaned
        let matches = DesktopApp.allCases.filter { $0.bundle.lowercased() == value || $0.name.cleaned == value }
        return matches.count == 1 ? matches.first : nil
    }

    /// A reusable local numeric-control capability. It works wherever the
    /// current window exposes a keypad, and verifies the computed display.
    func explicitKeypad(_ request: String, in view: View, check: () throws -> Void) async throws -> String? {
        let cleaned = request.cleaned
        let phrase = (DesktopApp.matchOpening(cleaned)?.1 ?? cleaned).sub(#"^(?:and|then) "#)
        guard let expression = KeypadExpression(phrase), let snapshot = view.snapshot else { return nil }
        try check()
        guard try await DesktopController(surface).enterExpression(expression, in: snapshot, check: check) else { return nil }
        return "Verified keypad result: \(expression.result)"
    }

    /// A literal-content request specifies both the operation and its payload.
    /// Compose the reusable new-document action without another model call.
    func explicitDocument(_ request: String, in view: View, check: () throws -> Void) async throws -> String? {
        guard view.snapshot != nil, let content = AgentGuard.literalDocumentRequest(request, app: view.observation.app) else { return nil }
        return try await execute(AgentDecision(op: .newDocument, target: "", text: content, progress: ""), in: view, check: check)
    }

    /// Execute a uniquely named user-requested control, without asking a
    /// language model to rediscover a label already present in accessibility.
    func explicitControl(_ request: String, in view: View, check: () throws -> Void) async throws -> String? {
        guard let intent = AgentGuard.controlIntent(request), view.snapshot != nil else { return nil }
        let matches = view.targets.enumerated().filter { item in
            item.element.node.names.contains { name in intent.names.contains(name.cleaned) }
                && !item.element.node.editable && !AgentGuard.dangerous(item.element.node.label)
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        let action = AgentDecision(op: intent.operation, target: String(match.offset + 1), text: "", progress: "")
        let result = try await execute(action, in: view, check: check)
        try check()
        let current = try await surface.snapshot()
        let title = (axValue(current.target.ax, "AXTitle") as? String ?? "").cleaned
        if intent.navigation, intent.names.contains(where: { title == $0 || title.hasPrefix($0 + " ") }) {
            return "Verified named navigation: \(title)"
        }
        if intent.operation == .select,
            current.nodes.contains(where: { CFEqual($0.ax, match.element.node.ax) && $0.selected }) {
            return "Verified selected control: \(match.element.node.label)"
        }
        if !intent.navigation, intent.operation == .click, result.hasPrefix("Observed state changed") {
            return "Verified named control activated: \(match.element.node.label)"
        }
        return nil
    }

    func observe(goal: String) async throws -> View {
        guard let target = surface.target else { return Self.unboundView }
        guard !AgentGuard.restrictedApp(target.app) else { throw LiveError("This application is unavailable for autonomous desktop control.") }
        let state = try await surface.observedSnapshot()
        rememberWindow(state.target)
        let frame = DesktopAX.frame(state.target.ax)
        let focused = DesktopAX.element(AXUIElementCreateApplication(state.target.pid), "AXFocusedUIElement")
        let roles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXDisclosureTriangle", "AXTab", "AXLink", "AXRow", "AXCell", "AXImage", "AXTextField", "AXTextArea", "AXComboBox", "AXMenuButton", "AXMenuItem", "AXSlider", "AXIncrementor", "AXOutline", "AXList", "AXMenuBarItem", "AXSearchField", "AXGroup"]
        let terms = Set(goal.cleaned.split(separator: " ").filter { $0.count > 2 }.map(String.init))
        let candidates = (state.nodes + menuNodes(state.target)).compactMap { node -> Target? in
            guard node.enabled, !node.secure, roles.contains(node.role) else { return nil }
            let rect = DesktopAX.frame(node.ax)
            guard !rect.isEmpty, frame.intersects(rect) || node.role == "AXMenuBarItem" || node.role == "AXMenuItem" else { return nil }
            let label = [node.label, node.identifier].first { !$0.isEmpty } ?? ""
            guard !label.isEmpty || node.editable || node.role == "AXCell" else { return nil }
            guard !AgentGuard.dangerous([node.label, node.identifier].joined(separator: " ")) else { return nil }
            let composer = node.identifier == "ChatBar_ComposerTextView" ? " ChatBar_ComposerTextView" : ""
            let name = "\(node.role) \(label.prefix(95))" + composer + (node.value.isEmpty || node.value == label ? "" : " value=\(node.value.prefix(100))") + (node.selected ? " selected" : "") + (focused.map { CFEqual($0, node.ax) } == true ? " focused" : "")
            return Target(node: node, rect: rect, name: name)
        }
        // Rank interaction targets by the request and focused element, but preserve
        // the actual window order as a tie breaker.
        let sorted = candidates.enumerated().sorted { a, b in
            func score(_ candidate: Target) -> Int {
                terms.filter { candidate.name.cleaned.contains($0) }.count * 3 + (candidate.name.hasSuffix(" focused") ? 6 : 0) + (candidate.node.editable ? 2 : 0)
            }
            let x = score(a.element), y = score(b.element)
            return x == y ? a.offset < b.offset : x > y
        }.prefix(50).map(\.element)
        let worksheet = office.worksheetDescription(state)
        let content = try (worksheet ?? surface.visibleText(state))
        let urls = ([DesktopAX.url(state.target.ax)] + state.nodes.filter { $0.role == "AXWebArea" }.map { DesktopAX.url($0.ax) }).compactMap { $0?.absoluteString }
        let location = urls.isEmpty ? "" : "Current location: \(urls.prefix(3).joined(separator: " | "))\n"
        let image = try? await surface.windowImage()
        let title = axValue(state.target.ax, "AXTitle") as? String ?? ""
        let lines = sorted.enumerated().map { "\($0.offset + 1): \($0.element.name)" }
        let gmailThread = urls.contains { URL(string: $0).flatMap(GmailAddress.init)?.thread != nil }
        let observation = AgentObservation(app: state.target.app.name, window: title, content: location + String(content.prefix(4000)), controls: lines, image: image, worksheet: worksheet != nil, gmailThread: gmailThread)
        return View(observation: observation, snapshot: state, targets: sorted, signature: signature(state))
    }

    func revisionTarget(in view: View) throws -> (id: String, source: String)? {
        guard let original = view.snapshot,
            !["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", DesktopApp.whatsapp.bundle, "com.apple.mail", "com.apple.MobileSMS"].contains(original.target.app.bundle),
            !view.observation.worksheet else { return nil }
        let fields = view.targets.enumerated().filter { $0.element.node.role == "AXTextArea" && $0.element.node.editable }
        guard fields.count == 1, let field = fields.first else { return nil }
        let current = try surface.validate()
        guard current.pid == original.target.pid, CFEqual(current.ax, original.target.ax),
            let value = axValue(field.element.node.ax, "AXValue") as? String,
            !value.isEmpty, value.utf8.count <= 12_000 else { return nil }
        return (String(field.offset + 1), value)
    }

    private func signature(_ state: DesktopSnapshot) -> String {
        state.nodes.filter { !$0.label.isEmpty || $0.editable || $0.selected }.prefix(300).map { "\($0.role) \($0.label) \($0.value) \($0.selected)" }.joined(separator: "\n")
    }
    private func menuNodes(_ window: DesktopWindow) -> [DesktopNode] {
        let app = AXUIElementCreateApplication(window.pid)
        guard let bar = DesktopAX.element(app, "AXMenuBar") else { return [] }
        let top = axValue(bar, "AXChildren") as? [AXUIElement] ?? []
        var nodes: [AXUIElement] = top
        for item in top {
            let menus = axValue(item, "AXChildren") as? [AXUIElement] ?? []
            for menu in menus where !DesktopAX.frame(menu).isEmpty {
                nodes.append(contentsOf: (axValue(menu, "AXChildren") as? [AXUIElement] ?? []).filter { !DesktopAX.frame($0).isEmpty })
            }
        }
        return nodes.prefix(60).map { item in
            func value(_ key: String) -> String { axValue(item, key) as? String ?? "" }
            return DesktopNode(ax: item, role: value("AXRole"), subrole: value("AXSubrole"), identifier: value("AXIdentifier"), title: value("AXTitle"), description: value("AXDescription"), help: value("AXHelp"), value: value("AXValue"), enabled: axValue(item, "AXEnabled") as? Bool ?? true, selected: axValue(item, "AXSelected") as? Bool ?? false)
        }
    }
    private func resolved(_ id: String, from view: View, live: DesktopSnapshot) throws -> Target {
        guard let index = Int(id), view.targets.indices.contains(index - 1) else { throw LiveError("Choose a numbered control from the current observation.") }
        let saved = view.targets[index - 1]
        guard let node = (live.nodes + menuNodes(live.target)).first(where: { CFEqual($0.ax, saved.node.ax) }), node.enabled, !node.secure,
            !AgentGuard.dangerous([node.label, node.identifier].joined(separator: " ")),
            node.label == saved.node.label, node.value == saved.node.value else { throw LiveError("The observed control changed; reobserve before acting.") }
        let rect = DesktopAX.frame(node.ax)
        guard !rect.isEmpty else { throw LiveError("The control is no longer visible.") }
        return Target(node: node, rect: rect, name: saved.name)
    }

    private func visualRect(_ value: String, in frame: CGRect, pid: pid_t) throws -> CGRect {
        let parts = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, parts.allSatisfy({ $0.isFinite && (0...1000).contains($0) }) else { throw LiveError("Use normalized x,y screen coordinates.") }
        let point = CGPoint(x: frame.minX + frame.width * parts[0] / 1000, y: frame.minY + frame.height * parts[1] / 1000)
        let rect = CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        surface.onTargetRect(rect)
        var hit: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
            let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else { throw LiveError("The visual target is covered or unavailable.") }
        let role = axValue(hit, "AXRole") as? String ?? ""
        let label = ["AXTitle", "AXDescription", "AXIdentifier", "AXSubrole"].compactMap { axValue(hit, $0) as? String }.joined(separator: " ")
        guard !AgentGuard.dangerous(label), ["AXLayoutArea", "AXImage", "AXCanvas", "AXScrollArea", "AXCell", "AXStaticText", "AXGroup"].contains(role) else { throw LiveError("Use the identified control instead of an ambiguous visual click.") }
        return rect
    }

    private func groundedVisualTarget(_ value: String, view: View, live: DesktopSnapshot) throws -> (Target, CGRect)? {
        let coordinates = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard coordinates.count == 2, coordinates.allSatisfy({ $0.isFinite && (0...1000).contains($0) }) else { throw LiveError("Invalid visual coordinate.") }
        let frame = DesktopAX.frame(live.target.ax)
        let point = CGPoint(x: frame.minX + frame.width * coordinates[0] / 1000, y: frame.minY + frame.height * coordinates[1] / 1000)
        let rect = CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        surface.onTargetRect(rect)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
        // Only observed, still-identical accessibility handles can authorize
        // a visual click on buttons, web links, or message UI.
        var current: AXUIElement? = hit
        for _ in 0..<12 {
            guard let node = current else { break }
            let label = ["AXTitle", "AXDescription", "AXIdentifier", "AXSubrole"].compactMap { axValue(node, $0) as? String }.joined(separator: " ")
            guard !AgentGuard.dangerous(label) else { throw LiveError("This control requires explicit review.") }
            if let index = view.targets.firstIndex(where: { CFEqual($0.node.ax, node) && $0.rect.contains(point) }),
                let target = try? resolved(String(index+1), from: view, live: live), target.rect.contains(point) {
                return (target, rect)
            }
            current = DesktopAX.element(node, "AXParent")
        }
        return nil
    }

    func execute(_ action: AgentDecision, in view: View, allowExistingGrid: Bool = false,
                 expectedText: String? = nil, check: () throws -> Void) async throws -> String {
        try check()
        if let current = surface.target { rememberWindow(current) }
        if action.op == .open {
            guard let app = Self.app(matching: action.target), !AgentGuard.restrictedApp(app) else { throw LiveError("Choose an available desktop application.") }
            if surface.target?.app == app, (try? surface.validate()) != nil {
                return "No observed change: \(app.name) is already open and in the foreground. Perform the remaining task inside this window."
            }
            surface.onDispatch()
            if let previous = windows[app] {
                try await surface.open(app, restoring: previous.ax, document: previous.document)
            } else { try await surface.open(app) }
            try check()
            let verified = try surface.validate()
            guard verified.app == app else { throw LiveError("The intended application did not open.") }
            rememberWindow(verified)
            return "Foreground application verified: \(app.name)"
        }
        guard let original = view.snapshot else { throw LiveError("Open an application first.") }
        let window = try surface.validate()
        guard !AgentGuard.restrictedApp(window.app),
            CFEqual(original.target.ax, window.ax), original.target.pid == window.pid else { throw LiveError("The target window changed or is unavailable for autonomous control.") }
        if action.op == .newDocument {
            guard !["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", DesktopApp.whatsapp.bundle, "com.apple.mail", "com.apple.MobileSMS"].contains(window.app.bundle) else { throw LiveError("Use the visible document creation control in this app.") }
            if window.app.bundle == "com.apple.iWork.Numbers" {
                try await office.newBlank(in: window.app, kind: "grid")
                try check()
                let created = try surface.validate()
                rememberWindow(created)
                createdDocuments[created.app] = created.ax
                if !action.text.isEmpty {
                    do {
                        try await office.set("A1", text: action.text, bulk: true)
                        try check()
                        return "Verified new document with worksheet data at A1: \(action.text.prefix(800))"
                    } catch {
                        try check()
                        return "Verified new document: worksheet created; some requested data is still unverified. Inspect the cells before continuing."
                    }
                }
                return "Verified new document: blank worksheet created."
            }
            if window.app.bundle == "com.apple.iWork.Pages" {
                try await office.newBlank(in: window.app, kind: "report")
                try check()
                rememberWindow(try surface.validate())
                if !action.text.isEmpty {
                    try await office.writeReport(action.text)
                    try check()
                    return "Verified new document contains the requested text: \(action.text.prefix(500))"
                }
                return "Verified new document: blank report created."
            }
            let result = try await surface.newDocument(text: action.text, in: window, check: check)
            let created = try surface.validate()
            rememberWindow(created)
            createdDocuments[created.app] = created.ax
            return result
        }
        if action.op == .navigate {
            guard ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac"].contains(window.app.bundle) else { throw LiveError("Open a web browser first.") }
            let text = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = action.target == "search" ? URL(string: Navigation.searchURL(text)) : URL(string: text)
            guard !text.isEmpty, let url, url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { throw LiveError("Use an HTTPS address or a search query.") }
            return try await surface.navigate(url, in: window, check: check)
        }
        let live = try await surface.snapshot()
        guard CFEqual(window.ax, live.target.ax), window.pid == live.target.pid else { throw LiveError("The target window changed.") }
        let frame = DesktopAX.frame(live.target.ax)
        if action.op == .gridWrite {
            guard view.observation.worksheet else { throw LiveError("Open a unique visible worksheet first.") }
            let created = createdDocuments[live.target.app].map { CFEqual($0, live.target.ax) } == true
            try office.bindGrid(in: live, allowExisting: allowExistingGrid || created)
            try check()
            try await office.set(action.target, text: action.text, bulk: true)
            try check()
            return "Verified worksheet cells starting at \(action.target): \(action.text.prefix(1000))"
        }
        let receipt = surface.beginTransition()
        defer { surface.endTransition(receipt) }
        switch action.op {
        case .navigate:
            throw LiveError("Navigation already handled.")
        case .click, .select, .type, .drag:
            let control = try resolved(action.target, from: view, live: live)
            try check()
            if action.op == .type {
                guard control.node.editable, !action.text.isEmpty else { throw LiveError("Select a verified editable field.") }
                if control.node.identifier == "ChatBar_ComposerTextView" { throw LiveError("Use the reviewed message draft capability.") }
                if view.observation.gmailThread && !control.node.names.joined(separator: " ").cleaned.matches(#"\bsearch\b"#) {
                    throw LiveError("Use the verified Gmail reply capability.")
                }
                let source = axValue(control.node.ax, "AXValue") as? String ?? control.node.value
                guard expectedText == nil || source == expectedText else { throw LiveError("The document changed during revision.") }
                if source == action.text { return "Verified editable field already contains the requested text: \(action.text.prefix(500))" }
                try await surface.paste(action.text, in: control.node, replace: source.isEmpty ? nil : source)
            } else if action.op == .drag {
                let destination = try resolved(action.text, from: view, live: live)
                surface.onTargetRect(control.rect.union(destination.rect))
                surface.onDispatch()
                try DesktopAX.drag(from: control.rect, to: destination.rect, in: frame, pid: live.target.pid)
            } else if action.op == .select {
                surface.onDispatch()
                if AXUIElementSetAttributeValue(control.node.ax, "AXSelected" as CFString, kCFBooleanTrue) != .success {
                    surface.onTargetRect(control.rect)
                    try DesktopAX.click(control.rect, in: frame, pid: live.target.pid, expected: control.node.ax)
                }
            } else {
                surface.onDispatch()
                if (try? DesktopAX.press(control.node.ax)) == nil {
                    surface.onTargetRect(control.rect)
                    try DesktopAX.click(control.rect, in: frame, pid: live.target.pid, expected: control.node.ax)
                }
            }
        case .key:
            let focused = DesktopAX.element(AXUIElementCreateApplication(live.target.pid), "AXFocusedUIElement")
            let label = focused.map { element in ["AXTitle", "AXDescription", "AXRole", "AXSubrole", "AXIdentifier"].compactMap { attribute in axValue(element, attribute) as? String }.joined(separator: " ") } ?? ""
            if AgentGuard.keypadSequence(action.target, labels: live.nodes.filter { $0.role == "AXButton" }.map(\.label)) {
                surface.onDispatch()
                try DesktopAX.agentKeypad(action.target, pid: live.target.pid)
                break
            }
            guard AgentGuard.allowedKey(action.target, focused: label, app: live.target.app.bundle) else { throw LiveError("That key could commit an unreviewed action. Use a verified control.") }
            surface.onDispatch()
            try DesktopAX.agentKey(action.target, pid: live.target.pid)
        case .point, .dragPoint:
            guard let observedImage = view.observation.image, signature(live) == view.signature,
                let currentImage = try await surface.windowImage(maxAge: .milliseconds(350)),
                await DesktopVision.sameRegion(observedImage, currentImage, point: action.target) else {
                throw LiveError("The visual target changed. Reobserve before acting.")
            }
            if action.op == .dragPoint {
                guard await DesktopVision.sameRegion(observedImage, currentImage, point: action.text) else {
                    throw LiveError("The visual destination changed.")
                }
            }
            try check()
            _ = try surface.validate()
            if action.op == .point, let (target, point) = try groundedVisualTarget(action.target, view: view, live: live) {
                surface.onDispatch()
                try DesktopAX.click(point, in: frame, pid: live.target.pid, expected: target.node.ax)
            } else {
                guard !["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", DesktopApp.whatsapp.bundle, "com.apple.mail", "com.apple.MobileSMS"].contains(live.target.app.bundle) else { throw LiveError("Use a grounded control for this browser or messaging window.") }
                let source = try visualRect(action.target, in: frame, pid: live.target.pid)
                surface.onTargetRect(source)
                surface.onDispatch()
                if action.op == .point { try DesktopAX.click(source, in: frame, pid: live.target.pid) }
                else { try DesktopAX.drag(from: source, to: visualRect(action.text, in: frame, pid: live.target.pid), in: frame, pid: live.target.pid) }
            }
        case .scroll:
            guard ["up", "down", "left", "right"].contains(action.target) else { throw LiveError("Choose a scroll direction.") }
            let vertical: Int32 = action.target == "up" ? 500 : action.target == "down" ? -500 : 0
            let horizontal: Int32 = action.target == "left" ? 500 : action.target == "right" ? -500 : 0
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0) else { throw LiveError("Scrolling unavailable.") }
            event.location = CGPoint(x: frame.midX, y: frame.midY)
            DesktopAX.markSynthetic(event)
            surface.onDispatch()
            event.postToPid(live.target.pid)
        case .wait:
            try await Task.sleep(for: .milliseconds(850))
        default: throw LiveError("This operation is handled by the session.")
        }
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(160))
            try check()
            guard let next = try? surface.focusedWindow(in: live.target, transition: receipt) else { continue }
            let state = try await surface.inspect(next)
            if !CFEqual(next.ax, live.target.ax), action.op == .type {
                throw LiveError("The document window changed during text entry.")
            }
            if action.op == .type, let index = Int(action.target), view.targets.indices.contains(index - 1),
                let field = state.nodes.first(where: { CFEqual($0.ax, view.targets[index - 1].node.ax) }),
                (axValue(field.ax, "AXValue") as? String ?? field.value) == action.text {
                try surface.adopt(next, transition: receipt)
                rememberWindow(next)
                return "Verified editable field now contains the requested text: \(action.text.prefix(500))"
            }
            if !CFEqual(next.ax, live.target.ax) || signature(state) != signature(live) {
                try surface.adopt(next, transition: receipt)
                rememberWindow(next)
                if action.op == .type { continue }
                return "Observed state changed after \(action.op.rawValue) \(action.target). Check the requested outcome."
            }
        }
        if action.op == .type { return "No observed verification of the requested text. Inspect the current field." }
        return "No observed state change after \(action.op.rawValue) \(action.target); do not assume success."
    }
}

/// The model's grammar is generated from live observations. The executor
/// still revalidates handles at dispatch, so a stale observation cannot act.
struct AgentActionCatalog {
    struct ModelAction: Codable, Equatable {
        let op: AgentDecision.Operation
        let target: String
        let text: String

        init(op: AgentDecision.Operation, target: String, text: String) {
            self.op = op
            self.target = target
            self.text = text
        }
        private enum CodingKeys: String, CodingKey { case op, target, text }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            op = try values.decode(AgentDecision.Operation.self, forKey: .op)
            target = try values.decode(String.self, forKey: .target)
            if let rows = try? values.decode([[String]].self, forKey: .text) {
                text = try Self.tabSeparated(rows)
            } else {
                text = try values.decode(String.self, forKey: .text)
            }
        }
        static func tabSeparated(_ rows: [[String]]) throws -> String {
            guard let first = rows.first, !first.isEmpty, rows.count <= 100, first.count <= 52,
                rows.allSatisfy({ $0.count == first.count && $0.allSatisfy { !$0.contains("\t") && !$0.contains("\n") && !$0.contains("\r") } }) else {
                throw LiveError("A worksheet payload must be a rectangular array of plain cell values.")
            }
            return rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        }
    }
    let apps: [String]
    let controls: [String]
    let editable: [String]
    let selectable: [String]
    let keys: [String]
    let browser: Bool
    let chat: Bool
    let contactAvailable: Bool
    let draftAvailable: Bool
    let reviewAvailable: Bool
    let visual: Bool
    let keypad: Bool
    let tentative: Bool
    let blocked: [AgentDecision]
    let nativeDocument: Bool
    let bound: Bool
    let worksheet: Bool
    let spreadsheetApp: Bool
    let scope: AgentActionScope
    static let installedApps = DesktopApp.allCases.filter { !AgentGuard.restrictedApp($0) }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    init(observation: AgentObservation, context: String, tentative: Bool, blocked: [AgentDecision] = [],
         scope: AgentActionScope = .normal, reviewAllowed: Bool = true) {
        let requested = context.cleaned
        bound = observation.app != "No selected app"
        let available = Self.installedApps.filter { $0.name.cleaned != observation.app.cleaned }
        apps = available.sorted { a, b in
            let scoreA = requested.contains(a.name.cleaned) ? 1 : 0
            let scoreB = requested.contains(b.name.cleaned) ? 1 : 0
            return scoreA == scoreB ? a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending : scoreA > scoreB
        }.map(\.name)
        func identifier(_ line: String) -> String? {
            guard let prefix = line.split(separator: ":", maxSplits: 1).first, Int(prefix) != nil else { return nil }
            return String(prefix)
        }
        controls = observation.controls.compactMap(identifier)
        editable = observation.controls.filter {
            $0.matches(#": AX(?:TextArea|TextField|ComboBox|SearchField)\b"#)
                && !$0.contains("ChatBar_ComposerTextView")
                && (!observation.gmailThread || $0.cleaned.matches(#"\bsearch\b"#))
        }.compactMap(identifier)
        selectable = observation.controls.filter { $0.matches(#": AX(?:Row|Cell|Image|Tab|Outline|List)\b"#) }.compactMap(identifier)
        let focused = observation.controls.first(where: { $0.hasSuffix(" focused") })?
            .components(separatedBy: " value=").first ?? ""
        let bundle = Self.installedApps.first(where: { $0.name.cleaned == observation.app.cleaned })?.bundle ?? observation.app
        keys = bound ? AgentGuard.permittedKeys.filter {
            AgentGuard.allowedKey($0, focused: focused, app: bundle)
                && (scope != .preserveCreatedDocument || $0 != "cmd+n")
        } : []
        browser = ["safari", "google chrome", "firefox", "microsoft edge"].contains(observation.app.cleaned)
        chat = observation.app.cleaned == "whatsapp" || observation.gmailThread
        let composer = observation.controls.contains { $0.contains("ChatBar_ComposerTextView") }
            || observation.content.localizedCaseInsensitiveContains("compose message")
        contactAvailable = observation.app.cleaned == "whatsapp"
        draftAvailable = chat && (!contactAvailable || composer)
        reviewAvailable = draftAvailable && reviewAllowed
        visual = observation.image != nil
        nativeDocument = !browser && !chat && observation.controls.contains { $0.contains("AXMenuBarItem File") || $0.contains("AXTextArea") }
            || OfficeControl.isSpreadsheet(observation.app)
        worksheet = observation.worksheet
        spreadsheetApp = OfficeControl.isSpreadsheet(observation.app)
        let buttonLabels = observation.controls.filter { $0.matches(#"^\d+: AXButton "#) }.map { $0.sub(#"^\d+: AXButton "#) }
        keypad = AgentGuard.keypadSequence("1", labels: buttonLabels)
        self.tentative = tentative
        self.blocked = blocked
        self.scope = scope
    }

    private func available(_ operation: AgentDecision.Operation, _ candidates: [String]) -> [String] {
        candidates.filter { value in !blocked.contains { $0.op == operation && $0.target == value } }
    }

    func accepts(_ action: ModelAction) -> Bool {
        if !scope.allows(action.op) { return false }
        if tentative && action.op != .open && action.op != .wait { return false }
        if !bound && ![AgentDecision.Operation.open, .wait, .ask].contains(action.op) { return false }
        if blocked.contains(where: { $0.op == action.op && $0.target == action.target && $0.text == action.text }) { return false }
        switch action.op {
        case .open: return apps.contains(action.target) && action.text.isEmpty
        case .click: return controls.contains(action.target) && action.text.isEmpty
        case .select: return selectable.contains(action.target) && action.text.isEmpty
        case .type: return editable.contains(action.target) && !action.text.isEmpty
        case .newDocument: return nativeDocument && action.target.isEmpty
        case .gridWrite: return worksheet && action.target.matches(#"^[A-Z]{1,2}[1-9][0-9]{0,2}$"#) && !action.text.isEmpty
        case .calculate: return bound && LocalArithmetic.operations.contains(action.target) && LocalArithmetic.operands(action.text) != nil
        case .key: return (keys.contains(action.target) || (keypad && action.target.matches(#"^[0-9+*/=×÷.\-]{1,80}$"#))) && action.text.isEmpty
        case .scroll: return ["up", "down", "left", "right"].contains(action.target) && action.text.isEmpty
        case .navigate:
            if action.target == "search" { return browser && !action.text.isEmpty }
            guard action.target == "url", let url = URL(string: action.text), url.scheme == "https",
                url.host != nil, url.user == nil, url.password == nil else { return false }
            return browser
        case .drag: return controls.contains(action.target) && controls.contains(action.text) && action.target != action.text
        case .locate: return visual && action.target.isEmpty && !action.text.isEmpty && !AgentGuard.dangerous(action.text)
        case .point: return visual && !action.target.isEmpty && action.text.isEmpty
        case .dragPoint: return visual && !browser && !chat && !action.target.isEmpty && !action.text.isEmpty
        case .contact: return contactAvailable && action.target.isEmpty && !action.text.isEmpty
        case .draft: return draftAvailable && action.target.isEmpty && !action.text.isEmpty
        case .review: return reviewAvailable && action.target.isEmpty && action.text.isEmpty
        case .wait: return action.target.isEmpty && action.text.isEmpty
        case .finish, .ask: return action.target.isEmpty && !action.text.isEmpty
        }
    }

    func grammar(compact: Bool) -> String {
        // GBNF string terminals contain the literal JSON representation of
        // each app name/identifier, including its quotes and escapes.
        func json(_ string: String) -> String { String(decoding: (try? JSONEncoder().encode(string)) ?? Data(), as: UTF8.self) }
        func terminal(_ string: String) -> String { json(string) }
        func literal(_ value: String) -> String { terminal(json(value)) }
        func choices(_ values: [String]) -> String { "(" + values.map(literal).joined(separator: " | ") + ")" }
        var actions: [String] = []
        func add(_ op: AgentDecision.Operation, target: String, text: String = "") {
            guard scope.allows(op) else { return }
            let prefix = compact ? terminal(json(op.rawValue) + ",") : terminal("\"op\":\"\(op.rawValue)\",\"target\":")
            let suffix = compact ? terminal(",") : terminal(",\"text\":")
            actions.append("(" + prefix + " " + target + " " + suffix + " " + (text.isEmpty ? literal("") : text) + ")")
        }
        let openApps = available(.open, apps)
        if !openApps.isEmpty { add(.open, target: choices(openApps)) }
        add(.wait, target: literal(""))
        if !tentative {
            let clicks = available(.click, controls), drags = available(.drag, controls)
            let selections = available(.select, selectable), fields = available(.type, editable)
            let shortcuts = available(.key, keys), directions = available(.scroll, bound ? ["up", "down", "left", "right"] : [])
            if !clicks.isEmpty { add(.click, target: choices(clicks)) }
            if !drags.isEmpty { add(.drag, target: choices(drags), text: choices(controls)) }
            if !selections.isEmpty { add(.select, target: choices(selections)) }
            if !fields.isEmpty { add(.type, target: choices(fields), text: "nonempty") }
            if nativeDocument {
                add(.newDocument, target: literal(""), text: spreadsheetApp ? "(" + literal("") + " | matrix)" : "optional-text")
            }
            if worksheet { add(.gridWrite, target: "cell-address", text: "matrix") }
            if bound { add(.calculate, target: choices(LocalArithmetic.operations), text: "numeric-array") }
            if !shortcuts.isEmpty { add(.key, target: keypad ? "(" + choices(shortcuts) + " | keypad)" : choices(shortcuts)) }
            else if keypad { add(.key, target: "keypad") }
            if !directions.isEmpty { add(.scroll, target: choices(directions)) }
            if browser {
                add(.navigate, target: literal("search"), text: "nonempty")
                add(.navigate, target: literal("url"), text: "https-address")
            }
            if contactAvailable { add(.contact, target: literal(""), text: "nonempty") }
            if draftAvailable { add(.draft, target: literal(""), text: "nonempty") }
            if reviewAvailable { add(.review, target: literal("")) }
            if visual {
                add(.locate, target: literal(""), text: "nonempty")
                add(.point, target: "coordinate")
                if !browser && !chat { add(.dragPoint, target: "coordinate", text: "coordinate") }
            }
            if bound { add(.finish, target: literal(""), text: "nonempty") }
            add(.ask, target: literal(""), text: "nonempty")
        }
        let root = compact ? ("root ::= \"[\" (" + actions.joined(separator: " | ") + ") \"]\"\n")
            : ("root ::= \"{\" (" + actions.joined(separator: " | ") + ") \"}\"\n")
        return root + #"""
        nonempty ::= "\"" character+ "\""
        optional-text ::= "\"" character* "\""
        character ::= [^"\\\x00-\x1F] | "\\" ["\\/bfnrt] | "\\u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F]
        keypad ::= "\"" [0-9+*/=×÷.\-]+ "\""
        coordinate ::= "\"" [0-9]+ "," [0-9]+ "\""
        cell-address ::= "\"" [A-Z] [A-Z]? [1-9] [0-9]? [0-9]? "\""
        https-address ::= "\"https://" [a-zA-Z0-9] [a-zA-Z0-9._~:/?#@!$&'()*+,;=%\-]* "\""
        numeric-array ::= "\"" "[" number ("," number)* "]" "\""
        number ::= "-"? [0-9]+ ("." [0-9]+)?
        matrix ::= "[" row ("," row)* "]"
        row ::= "[" optional-text ("," optional-text)* "]"
        """#
    }
}

/// Model-format adapter for GUI-Owl's relative coordinate tool calls.
/// Its parsed output always enters the ordinary action validation path.
struct VisualAgentAction: Decodable {
    struct Envelope: Decodable { let name: String; let arguments: VisualAgentAction }
    let action: String
    let coordinate: [Int]?
    let coordinate2: [Int]?
    let keys: [String]?
    let text: String?
    let direction: String?
    let status: String?

    func translate(observation: AgentObservation) -> AgentDecision? {
        func decision(_ op: AgentDecision.Operation, _ target: String = "", _ payload: String = "") -> AgentDecision {
            AgentDecision(op: op, target: target, text: payload, progress: "")
        }
        func point(_ values: [Int]?) -> String? {
            guard let values, values.count == 2, values.allSatisfy({ (0...1000).contains($0) }) else { return nil }
            return values.map(String.init).joined(separator: ",")
        }
        switch action {
        case "click": return point(coordinate).map { decision(.point, $0) }
        case "drag":
            guard let source = point(coordinate), let destination = point(coordinate2) else { return nil }
            return decision(.dragPoint, source, destination)
        case "type":
            guard let text, !text.isEmpty, let field = observation.controls.first(where: { $0.hasSuffix(" focused") && $0.matches(#": AX(?:TextArea|TextField|ComboBox|SearchField)\b"#) }),
                let id = field.split(separator: ":", maxSplits: 1).first else { return nil }
            return decision(.type, String(id), text)
        case "key":
            guard let keys, !keys.isEmpty else { return nil }
            let aliases = ["command": "cmd", "super": "cmd", "control": "ctrl", "esc": "escape", "enter": "return", "option": "alt"]
            let key = keys.map { aliases[$0.lowercased()] ?? $0.lowercased() }.joined(separator: "+")
            guard AgentGuard.permittedKeys.contains(key) || key.matches(#"^[0-9+*/=×÷.\-]{1,80}$"#) else { return nil }
            return decision(.key, key)
        case "scroll":
            guard let direction, ["up", "down", "left", "right"].contains(direction) else { return nil }
            return decision(.scroll, direction)
        case "open":
            guard let text, DesktopApp.allCases.contains(where: { $0.name.cleaned == text.cleaned }) else { return nil }
            return decision(.open, text)
        case "navigate":
            guard let text, !text.isEmpty else { return nil }
            return decision(.navigate, text.hasPrefix("https://") ? "url" : "search", text)
        case "contact": return text.map { decision(.contact, "", $0) }
        case "draft": return text.map { decision(.draft, "", $0) }
        case "review": return decision(.review)
        case "wait": return decision(.wait)
        case "terminate": return decision(status == "success" ? .finish : .ask, "", text ?? "Please check the current app.")
        case "ask": return text.map { decision(.ask, "", $0) }
        default: return nil
        }
    }

    static let grammar = #"""
    root ::= "<tool_call>" ws "{\"name\":\"computer_use\",\"arguments\":{" (click | drag | typing | key | scroll | text-action | empty-action | terminate) "}}" ws "</tool_call>"
    click ::= "\"action\":\"click\",\"coordinate\":" coordinate
    drag ::= "\"action\":\"drag\",\"coordinate\":" coordinate ",\"coordinate2\":" coordinate
    typing ::= "\"action\":\"type\",\"text\":" string
    key ::= "\"action\":\"key\",\"keys\":[" string ("," string)* "]"
    scroll ::= "\"action\":\"scroll\",\"direction\":" ("\"up\"" | "\"down\"" | "\"left\"" | "\"right\"")
    text-action ::= "\"action\":" ("\"open\"" | "\"navigate\"" | "\"contact\"" | "\"draft\"" | "\"ask\"") ",\"text\":" string
    empty-action ::= "\"action\":" ("\"review\"" | "\"wait\"")
    terminate ::= "\"action\":\"terminate\",\"status\":" ("\"success\"" | "\"failure\"") ",\"text\":" string
    coordinate ::= "[" number "," ws number "]"
    number ::= [0-9] [0-9]? [0-9]? [0-9]?
    string ::= "\"" ([^"\\\x00-\x1F] | "\\" ["\\/bfnrt] | "\\u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F])+ "\""
    ws ::= [ \t\n\r]*
    """#
}
