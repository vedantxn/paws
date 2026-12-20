import AppKit
import ApplicationServices

extension Integration {
    /// Exercise the production structured worksheet primitive in Numbers.
    /// A newly created window is mandatory before any cell can be changed.
    @MainActor static func worksheetFixture() async throws {
        guard AXIsProcessTrusted() else { throw LiveError("Accessibility is required for the isolated worksheet test.") }
        let numbers = DesktopApp(bundle: "com.apple.iWork.Numbers", name: "Numbers")
        let previouslyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: numbers.bundle)
        var existing = previouslyRunning.flatMap { app in
            (axValue(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") as? [AXUIElement]) ?? []
        }
        let previousForeground = NSWorkspace.shared.frontmostApplication
        let surface = DesktopSurface()
        let controller = UniversalController(surface)
        var created: DesktopWindow?
        func cleanup() async {
            if let window = created, !existing.contains(where: { CFEqual($0, window.ax) }),
                let running = NSRunningApplication(processIdentifier: window.pid) {
                // Do not bring a test document forward after a user takeover.
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid {
                    if let close = DesktopAX.element(window.ax, "AXCloseButton") { try? DesktopAX.press(close) }
                    for _ in 0..<15 {
                        let app = AXUIElementCreateApplication(window.pid)
                        let open = axValue(app, "AXWindows") as? [AXUIElement] ?? []
                        var sheets = axValue(window.ax, "AXSheets") as? [AXUIElement] ?? []
                        if previouslyRunning.isEmpty, let focused = DesktopAX.element(app, "AXFocusedWindow"),
                            axValue(focused, "AXRole") as? String == "AXSheet" {
                            sheets.append(focused)
                        }
                        for sheet in sheets {
                            let target = DesktopWindow(app: window.app, pid: window.pid, ax: sheet)
                            if let state = try? DesktopAX.scan(target), let discard = state.nodes.first(where: {
                                $0.role == "AXButton" && ($0.identifier == "DontSaveButton" || ["delete", "don’t save", "don't save", "discard"].contains($0.label.lowercased()))
                            }) { try? DesktopAX.press(discard.ax) }
                        }
                        if sheets.isEmpty, !open.contains(where: { CFEqual($0, window.ax) }) { break }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    if previouslyRunning.isEmpty { running.terminate() }
                    previousForeground?.activate()
                }
            }
            surface.clear()
        }
        func grade(_ window: DesktopWindow, expected: [[String]]) throws {
            let state = try DesktopAX.scan(window)
            guard let table = state.nodes.first(where: { $0.role == "AXTable" }) else { throw LiveError("No worksheet to grade.") }
            let rows = (axValue(table.ax, "AXRows") as? [AXUIElement]) ?? (axValue(table.ax, "AXChildren") as? [AXUIElement] ?? []).filter { axValue($0, "AXRole") as? String == "AXRow" }
            guard rows.count >= expected.count else { throw LiveError("Worksheet has too few rows.") }
            for (r, values) in expected.enumerated() {
                let cells = (axValue(rows[r], "AXChildren") as? [AXUIElement] ?? []).filter { axValue($0, "AXRole") as? String == "AXCell" }
                guard cells.count >= values.count else { throw LiveError("Worksheet has too few columns.") }
                for (c, value) in values.enumerated() {
                    let actual = ["AXValue", "AXTitle", "AXDescription"].compactMap { key in axValue(cells[c], key).map { String(describing: $0) } }.joined(separator: "\n")
                    guard actual.components(separatedBy: "\n").contains(where: { $0 == value || $0.hasPrefix(value + ",") }) else {
                        throw LiveError("Cell \(r+1),\(c+1) did not equal the isolated expected value.")
                    }
                }
            }
        }
        do {
            try await surface.open(numbers)
            let initial = try surface.validate()
            let openedWindows = (axValue(AXUIElementCreateApplication(initial.pid), "AXWindows") as? [AXUIElement]) ?? [initial.ax]
            existing.append(contentsOf: openedWindows)
            let view = UniversalController.View(observation: AgentObservation(app: numbers.name, window: "", content: "", controls: [], image: nil),
                snapshot: DesktopSnapshot(target: initial, nodes: [], capturedAt: .now), targets: [], signature: "")
            let operation = AgentDecision(op: .newDocument, target: "", text: "Route\tKilometers\nNorth\t18\nSouth\t42\nWest\t25", progress: "")
            let start = ContinuousClock.now
            let receipt = try await controller.execute(operation, in: view, check: {})
            created = try surface.validate()
            guard let sheet = created, !existing.contains(where: { CFEqual($0, sheet.ax) }), !CFEqual(initial.ax, sheet.ax) else {
                throw LiveError("The worksheet was not a distinct new test window.")
            }
            try grade(sheet, expected: [["Route", "Kilometers"], ["North", "18"], ["South", "42"], ["West", "25"]])
            log("WORKSHEET 8 cells verified \(start.duration(to: .now)) · \(receipt)")
            let observed = try await controller.observe(goal: "Change cell B3 to 44")
            let update = AgentDecision(op: .gridWrite, target: "B3", text: "44", progress: "")
            let updateStart = ContinuousClock.now
            _ = try await controller.execute(update, in: observed, check: {})
            try grade(sheet, expected: [["Route", "Kilometers"], ["North", "18"], ["South", "44"], ["West", "25"]])
            log("WORKSHEET revision verified \(updateStart.duration(to: .now))")
            await cleanup()
        } catch {
            if created == nil, let window = surface.target, !existing.contains(where: { CFEqual($0, window.ax) }) { created = window }
            await cleanup()
            throw error
        }
    }
}
