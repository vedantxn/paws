import AppKit
import ApplicationServices

struct BenchmarkTask: Decodable {
    struct Check: Decodable {
        let app: String
        let role: String?
        let contains: String?
        let equals: String?
        let absent: String?
        let window: String?
        let urlContains: String?
        let newWindow: Bool?
        let cell: String?
        let reviewRecipient: String?
        let reviewText: String?
    }
    let id: String
    let category: String
    let instructions: [String]
    let checks: [Check]
    let intervalSeconds: Double?
    let timeoutSeconds: Double
    let newWindowCounts: [String: Int]?
}

struct BenchmarkResult: Codable {
    let id: String
    let category: String
    let model: String
    let passed: Bool
    let elapsedSeconds: Double
    let passedChecks: Int
    let totalChecks: Int
    let overlappingInstructions: Int
    let inputMode: String
    let firstActionSeconds: Double?
    let actionCount: Int
    let status: String
}

extension Integration {
    @available(macOS 26, *) @MainActor private static func grade(_ checks: [BenchmarkTask.Check],
                                         initialWindows: [String: [AXUIElement]], ui: Live,
                                         session: LiveSession, fixtures: Bool) -> Int {
        // All checks for one document must match the same physical window.
        // Cross-app workflows can be graded even after the agent leaves an app.
        let groups = Dictionary(grouping: checks) { check in
            "\(check.app)\u{0}\(check.window ?? "")\u{0}\(check.newWindow == true)"
        }
        var total = 0
        for group in groups.values {
            guard let first = group.first else { continue }
            var best = 0
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: first.app) {
                let app = DesktopApp(bundle: first.app, name: running.localizedName ?? first.app)
                let windows: [AXUIElement]
                if fixtures || first.newWindow == true || first.window != nil {
                    windows = (axValue(AXUIElementCreateApplication(running.processIdentifier), "AXWindows") as? [AXUIElement]) ?? []
                } else if let target = session.desktop.target, target.pid == running.processIdentifier {
                    windows = [target.ax]
                } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier,
                    let window = try? axWindow(running.processIdentifier) {
                    windows = [window]
                } else { continue }
                for window in windows {
                    let title = axValue(window, "AXTitle") as? String ?? ""
                    if first.newWindow == true && (initialWindows[first.app] ?? []).contains(where: { CFEqual($0, window) }) { continue }
                    if let name = first.window, !title.localizedCaseInsensitiveContains(name) { continue }
                    guard let snapshot = try? DesktopAX.scan(DesktopWindow(app: app, pid: running.processIdentifier, ax: window)) else { continue }
                    var count = 0
                    for check in group {
                        let nodes = snapshot.nodes.filter { check.role == nil || $0.role == check.role }
                        var content = nodes.map { $0.label + "\n" + $0.value }.joined(separator: "\n")
                        var exact = nodes.map(\.value)
                        if let address = check.cell {
                            guard let coordinate = OfficeControl.address(address), let table = snapshot.nodes.first(where: { $0.role == "AXTable" }) else { continue }
                            let rows = (axValue(table.ax, "AXRows") as? [AXUIElement]) ?? (axValue(table.ax, "AXChildren") as? [AXUIElement] ?? []).filter { axValue($0, "AXRole") as? String == "AXRow" }
                            guard rows.indices.contains(coordinate.row) else { continue }
                            let cells = (axValue(rows[coordinate.row], "AXChildren") as? [AXUIElement] ?? []).filter { axValue($0, "AXRole") as? String == "AXCell" }
                            guard cells.indices.contains(coordinate.column) else { continue }
                            let cell = cells[coordinate.column]
                            exact = ["AXValue", "AXTitle", "AXDescription"].compactMap { attribute in axValue(cell, attribute).map { String(describing: $0) } }
                            content = exact.joined(separator: "\n")
                        }
                        let urls = snapshot.nodes.compactMap { DesktopAX.url($0.ax)?.absoluteString }
                        if check.reviewRecipient.map({ ui.sendReview?.recipient.localizedCaseInsensitiveContains($0) == true }) ?? true,
                            check.reviewText.map({ ui.sendReview?.text == $0 }) ?? true,
                            check.contains.map({ content.localizedCaseInsensitiveContains($0) }) ?? true,
                            check.equals.map({ expected in exact.contains(expected) }) ?? true,
                            check.absent.map({ !content.localizedCaseInsensitiveContains($0) }) ?? true,
                            check.urlContains.map({ needle in urls.contains(where: { $0.contains(needle) }) }) ?? true { count += 1 }
                    }
                    best = max(best, count)
                }
            }
            total += best
        }
        return total
    }

    @MainActor private static func startFixtures() async throws -> [NSRunningApplication] {
        var launched: [NSRunningApplication] = []
        let bootstrap = DesktopSurface()
        defer { bootstrap.clear() }
        do {
            for (fixture, _) in DesktopApp.fixtureApplications {
                try await bootstrap.open(fixture)
                guard let target = bootstrap.target, let app = NSRunningApplication(processIdentifier: target.pid) else {
                    throw LiveError("The fixture window did not bind.")
                }
                launched.append(app)
                var ready = false
                var count = 0
                for _ in 0..<50 {
                    let windows = (axValue(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") as? [AXUIElement]) ?? []
                    count = windows.count
                    if count >= 2 { ready = true; break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard ready else { throw LiveError("The disposable workflow fixture did not initialize: \(fixture.name), \(count) visible AX windows.") }
            }
            guard launched.count == 2 else { throw LiveError("Two disposable test apps are required.") }
            return launched
        } catch {
            for (fixture, _) in DesktopApp.fixtureApplications {
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: fixture.bundle) { app.terminate() }
            }
            throw error
        }
    }

    @MainActor private static func closeFixtures(_ apps: [NSRunningApplication], restore previous: NSRunningApplication?) async {
        let front = NSWorkspace.shared.frontmostApplication
        let restore = apps.contains { $0.processIdentifier == front?.processIdentifier }
        for app in apps { app.terminate() }
        for _ in 0..<15 where apps.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(80))
        }
        for app in apps where !app.isTerminated { app.forceTerminate() }
        if restore { previous?.activate() }
    }

    @available(macOS 26, *) @MainActor
    static func universalBenchmark(ui: Live, session: LiveSession, args: [String], model: String) async throws {
        guard let index = args.firstIndex(of: "--benchmark-manifest"), args.indices.contains(index + 1) else {
            throw LiveError("Specify --benchmark-manifest with a task manifest path.")
        }
        let manifest = try JSONDecoder().decode([BenchmarkTask].self, from: Data(contentsOf: URL(fileURLWithPath: args[index + 1])))
        let selected = args.firstIndex(of: "--benchmark-cases").flatMap { args.dropFirst($0 + 1).first }.map { Set($0.split(separator: ",").map(String.init)) }
        let cases = manifest.filter { selected?.contains($0.id) ?? true }
        guard !cases.isEmpty else { throw LiveError("No benchmark tasks selected.") }
        var successes = 0
        let fixtures = args.contains("--fixture-workflows")
        for task in cases {
            guard ui.active else { throw LiveError("Desktop trial stopped by user.") }
            await session.resetUniversalTrial()
            let previousForeground = NSWorkspace.shared.frontmostApplication
            let fixtureApps = fixtures ? try await startFixtures() : []
            defer {
                let front = NSWorkspace.shared.frontmostApplication
                let restore = fixtureApps.contains { $0.processIdentifier == front?.processIdentifier && !$0.isTerminated }
                for app in fixtureApps where !app.isTerminated { app.terminate() }
                if restore { previousForeground?.activate() }
            }
            let initialWindows: [String: [AXUIElement]] = Dictionary(uniqueKeysWithValues: Set(task.checks.map(\.app)).map { bundle in
                let windows = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).flatMap { application in
                    axValue(AXUIElementCreateApplication(application.processIdentifier), "AXWindows") as? [AXUIElement] ?? []
                }
                return (bundle, windows)
            })
            let began = Date()
            var overlaps = 0
            var offset = 0.0
            for instruction in task.instructions {
                guard ui.active, !ui.paused else { break }
                if session.working { overlaps += 1 }
                if args.contains("--streamed") {
                    offset += try await streamAgentUtterance(instruction, session: session, offset: offset) + 1
                    Integration.log("STREAMED_UTTERANCE \(instruction)")
                } else {
                    let spoken = args.contains("--recorded") ? try await prerecordedCommand(instruction) : instruction
                    if !ui.active || ui.paused { break }
                    session.submit(spoken)
                    Integration.log("INSTRUCTION \(spoken)")
                }
                if task.instructions.count > 1 { try await Task.sleep(for: .seconds(task.intervalSeconds ?? 2)) }
            }
            let deadline = began.addingTimeInterval(task.timeoutSeconds)
            while session.working || session.trialHasPendingInput, ui.active, !ui.paused, Date() < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let timeout = (session.working || session.trialHasPendingInput) && Date() >= deadline
            if timeout { session.pause() }
            var passedChecks = grade(task.checks, initialWindows: initialWindows, ui: ui, session: session, fixtures: fixtures)
            for (bundle, expected) in task.newWindowCounts ?? [:] {
                let current = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).flatMap { app in
                    (axValue(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") as? [AXUIElement]) ?? []
                }
                let count = current.filter { window in
                    !(initialWindows[bundle] ?? []).contains(where: { CFEqual($0, window) })
                }.count
                if count == expected { passedChecks += 1 }
            }
            let totalChecks = task.checks.count + (task.newWindowCounts?.count ?? 0)
            let passed = !timeout && ui.active && !ui.paused && passedChecks == totalChecks && totalChecks > 0
            if passed { successes += 1 }
            let result = BenchmarkResult(id: task.id, category: task.category, model: model, passed: passed,
                elapsedSeconds: Date().timeIntervalSince(began), passedChecks: passedChecks, totalChecks: totalChecks,
                overlappingInstructions: overlaps, inputMode: args.contains("--streamed") ? "streamed-ASR" : args.contains("--recorded") ? "recorded-ASR" : "text", firstActionSeconds: session.trialFirstActionSeconds, actionCount: session.trialActionCount, status: timeout ? "timeout" : ui.status)
            let encoded = try JSONEncoder().encode(result)
            Integration.log("BENCHMARK_RESULT " + String(decoding: encoded, as: UTF8.self))
            if fixtures {
                let interrupted = ui.paused
                await session.resetUniversalTrial()
                await closeFixtures(fixtureApps, restore: previousForeground)
                if interrupted { break }
            }
            if !ui.active || ui.paused { break }
        }
        Integration.log("UNIVERSAL SCORE \(successes)/\(cases.count) · native smoke evaluation")
    }
}
