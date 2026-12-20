import Foundation

struct GroundingProbe: Decodable {
    let id: String
    let instruction: String
    let kind: String
    let box: [Double]
    let image: String
}

struct GroundingResult: Encodable {
    let id: String
    let model: String
    let kind: String
    let passed: Bool
    let seconds: Double
    let point: [Int]?
    let error: String?
    let timing: Brain.InferenceTiming?
}

@MainActor func qualifyGroundingModel(_ model: String) async throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["PAWS_QUALIFICATION_MANIFEST"] else { throw LiveError("Specify PAWS_QUALIFICATION_MANIFEST.") }
    let manifest = URL(fileURLWithPath: path)
    let probes = try JSONDecoder().decode([GroundingProbe].self, from: Data(contentsOf: manifest))
    guard !probes.isEmpty else { throw LiveError("No grounding probes.") }
    let brain = Brain()
    defer { brain.stop() }
    try await brain.start(configuration: qualificationConfiguration(model, env: env))
    let encoder = JSONEncoder()
    var successes = 0
    for probe in probes {
        guard probe.box.count == 4, probe.box.allSatisfy({ (0...1).contains($0) }) else { throw LiveError("Invalid frozen bounding box.") }
        let data = try Data(contentsOf: manifest.deletingLastPathComponent().appending(path: probe.image))
        let start = Date()
        var point: [Int]?
        var failure: String?
        do { point = try await brain.groundTarget(probe.instruction, image: data) }
        catch { failure = error.localizedDescription }
        let passed = point.map { coordinate in
            let x = Double(coordinate[0]) / 1000
            let y = Double(coordinate[1]) / 1000
            return (probe.box[0]...(probe.box[0]+probe.box[2])).contains(x)
                && (probe.box[1]...(probe.box[1]+probe.box[3])).contains(y)
        } ?? false
        if passed { successes += 1 }
        let result = GroundingResult(id: probe.id, model: model, kind: probe.kind, passed: passed,
            seconds: Date().timeIntervalSince(start), point: point, error: failure, timing: brain.lastInferenceTiming)
        print("GROUNDING_RESULT " + String(decoding: try encoder.encode(result), as: UTF8.self))
        fflush(nil)
    }
    print("GROUNDING_SCORE \(model) \(successes)/\(probes.count) · external macOS screenshot subset")
}
