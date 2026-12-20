import Foundation

/// This suite executes the production decision model against frozen desktop
/// observations. It does not create, focus, inspect or modify real windows.
struct QualificationProbe: Decodable {
    struct Expected: Decodable {
        let op: AgentDecision.Operation
        let target: String?
        let text: String?
        let contains: [String]?

        func matches(_ decision: AgentDecision) -> Bool {
            decision.op == op && (target == nil || decision.target == target)
                && (text == nil || decision.text == text)
                && (contains ?? []).allSatisfy { decision.text.localizedCaseInsensitiveContains($0) }
        }
    }
    let id: String
    let category: String
    let context: String
    let app: String
    let window: String
    let content: String
    let controls: [String]
    let expected: [Expected]
}

struct QualificationResult: Encodable {
    let id: String
    let category: String
    let model: String
    let passed: Bool
    let seconds: Double
    let operation: String?
    let target: String?
    let text: String?
    let error: String?
    let timing: Brain.InferenceTiming?
}

@MainActor func qualifyActionModel(_ model: String) async throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["PAWS_QUALIFICATION_MANIFEST"] else { throw LiveError("Specify PAWS_QUALIFICATION_MANIFEST.") }
    let probes = try JSONDecoder().decode([QualificationProbe].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    guard !probes.isEmpty else { throw LiveError("The qualification manifest is empty.") }
    let brain = Brain()
    defer { brain.stop() }
    try await brain.start(configuration: qualificationConfiguration(model, env: env))
    let encoder = JSONEncoder()
    var passed = 0
    for probe in probes {
        let started = Date()
        let observation = AgentObservation(app: probe.app, window: probe.window, content: probe.content, controls: probe.controls, image: nil)
        var decision: AgentDecision?
        var failure: String?
        do { decision = try await brain.decideAgent(context: probe.context, observation: observation, tentative: false) }
        catch { failure = error.localizedDescription }
        let correct = decision.map { actual in probe.expected.contains { $0.matches(actual) } } ?? false
        if correct { passed += 1 }
        let result = QualificationResult(id: probe.id, category: probe.category, model: model, passed: correct,
            seconds: Date().timeIntervalSince(started), operation: decision?.op.rawValue, target: decision?.target, text: decision?.text, error: failure,
            timing: brain.lastInferenceTiming)
        print("QUALIFICATION_RESULT " + String(decoding: try encoder.encode(result), as: UTF8.self))
        fflush(nil)
    }
    print("QUALIFICATION_SCORE \(model) \(passed)/\(probes.count) · offline next-action decisions")
}

@MainActor func qualificationConfiguration(_ model: String, env: [String: String]) throws -> Brain.Configuration {
    var configuration: Brain.Configuration
    if let installed = Brain.Model(rawValue: model) {
        configuration = Brain.Configuration.installed(installed)
    } else {
        guard let weights = env["PAWS_QUALIFICATION_WEIGHTS"], let projector = env["PAWS_QUALIFICATION_PROJECTOR"] else {
            throw LiveError("Specify local weights and projector for the candidate.")
        }
        configuration = Brain.Configuration(weights: URL(fileURLWithPath: weights), projection: URL(fileURLWithPath: projector), contextTokens: 6144, prefersFrames: false)
    }
    configuration.compactActions = env["PAWS_QUALIFICATION_FORMAT"] != "verbose"
    if let value = env["PAWS_QUALIFICATION_IMAGE_TOKENS"].flatMap(Int.init) { configuration.imageTokens = value }
    if let value = env["PAWS_QUALIFICATION_SPEC"].flatMap(Brain.Configuration.Speculation.init) { configuration.speculation = value }
    return configuration
}

struct DocumentEditProbe: Decodable {
    let id: String
    let source: String
    let instruction: String
    let expected: String
}

struct DocumentEditResult: Encodable {
    let id: String
    let model: String
    let passed: Bool
    let seconds: Double
    let text: String?
    let error: String?
    let timing: Brain.InferenceTiming?
}

@MainActor func qualifyDocumentEdits(_ model: String) async throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["PAWS_QUALIFICATION_MANIFEST"] else { throw LiveError("Specify PAWS_QUALIFICATION_MANIFEST.") }
    let probes = try JSONDecoder().decode([DocumentEditProbe].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let brain = Brain()
    defer { brain.stop() }
    try await brain.start(configuration: qualificationConfiguration(model, env: env))
    let encoder = JSONEncoder()
    var count = 0
    for probe in probes {
        let start = Date()
        var actual: String?
        var failure: String?
        do {
            if env["PAWS_EDIT_STYLE"] == "rewrite" { actual = try await brain.rewriteDocument(source: probe.source, instruction: probe.instruction) }
            else { actual = try await brain.editDocument(source: probe.source, instruction: probe.instruction) }
        }
        catch { failure = error.localizedDescription }
        let passed = actual == probe.expected
        if passed { count += 1 }
        let result = DocumentEditResult(id: probe.id, model: model, passed: passed,
            seconds: Date().timeIntervalSince(start), text: actual, error: failure, timing: brain.lastInferenceTiming)
        print("EDIT_RESULT " + String(decoding: try encoder.encode(result), as: UTF8.self))
        fflush(nil)
    }
    print("EDIT_SCORE \(model) \(count)/\(probes.count)")
}
