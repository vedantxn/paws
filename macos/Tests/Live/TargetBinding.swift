import AppKit
import ApplicationServices
import ScreenCaptureKit

extension Integration {
    /// Native AX and keyboard paths against two disposable applications. No
    /// personal app is selected, inspected, or used as an execution target.
    @MainActor static func targetBindingFixtures(primary: URL, secondary: URL) async throws {
        guard AXIsProcessTrusted() else { throw LiveError("Grant Accessibility to Paws to run the native fixture checks.") }
        let original = NSWorkspace.shared.frontmostApplication
        let surface = DesktopSurface()
        var launched: [NSRunningApplication] = []
        defer {
            surface.clear()
            let foreground = NSWorkspace.shared.frontmostApplication
            let restore = launched.contains { $0.processIdentifier == foreground?.processIdentifier }
            for app in launched { app.terminate() }
            if restore { original?.activate() }
        }
        func launch(_ url: URL) async throws -> NSRunningApplication {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            launched.append(app)
            return app
        }
        func window(_ app: NSRunningApplication, named title: String) throws -> DesktopWindow {
            let elements = (axValue(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") as? [AXUIElement]) ?? []
            guard let bundle = app.bundleIdentifier,
                let match = elements.first(where: { axValue($0, "AXTitle") as? String == title }) else {
                let titles = elements.compactMap { axValue($0, "AXTitle") as? String }.joined(separator: ", ")
                throw LiveError("Fixture window \(title) unavailable. Observed fixture windows: \(titles)")
            }
            return DesktopWindow(app: DesktopApp(bundle: bundle, name: app.localizedName ?? bundle), pid: app.processIdentifier, ax: match)
        }
        func contents(_ window: DesktopWindow) throws -> String {
            let snapshot = try DesktopAX.scan(window)
            return snapshot.nodes.filter { $0.role == "AXTextArea" }.map(\.value).joined(separator: "\n")
        }
        func raise(_ window: DesktopWindow) async throws {
            guard let running = NSRunningApplication(processIdentifier: window.pid) else { throw LiveError("Fixture closed.") }
            running.activate()
            _ = AXUIElementPerformAction(window.ax, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(window.ax, kAXMainAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<20 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
                    let focused = try? axWindow(window.pid), CFEqual(focused, window.ax) { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw LiveError("Could not focus the temporary fixture window.")
        }
        let first = try await launch(primary)
        guard let firstBundle = first.bundleIdentifier else { throw LiveError("Fixture has no bundle identity.") }
        let app = DesktopApp(bundle: firstBundle, name: first.localizedName ?? "Paws Target Fixture")
        for _ in 0..<20 {
            if (try? window(first, named: "Unrelated fixture")) != nil && (try? window(first, named: "Task fixture")) != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let unrelated = try window(first, named: "Unrelated fixture")
        let originalTask = try window(first, named: "Task fixture")
        // Check the real capture API in the signed app's permission context.
        // Only the disposable task window is captured, and pixels stay in memory.
        log("FIXTURE screen preflight \(CGPreflightScreenCaptureAccess())")
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let frame = DesktopAX.frame(originalTask.ax)
            let candidates = content.windows.filter {
                $0.owningApplication?.processID == first.processIdentifier && $0.isOnScreen &&
                    frame.insetBy(dx: -4, dy: -4).contains($0.frame)
            }
            if candidates.count == 1, let candidate = candidates.first {
                let configuration = SCStreamConfiguration()
                configuration.width = max(1, Int(candidate.frame.width))
                configuration.height = max(1, Int(candidate.frame.height))
                configuration.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: candidate), configuration: configuration)
                log("FIXTURE screen capture succeeded \(image.width)x\(image.height)")
            } else {
                log("FIXTURE screen capture target unavailable")
            }
        } catch {
            let failure = error as NSError
            log("FIXTURE screen capture failed \(failure.domain) \(failure.code)")
        }
        try await raise(originalTask)
        try await surface.open(app, restoring: originalTask.ax)
        let start = ContinuousClock.now
        let result = try await surface.newDocument(text: "An isolated document.", in: originalTask, check: {})
        let creationTime = start.duration(to: .now)
        guard result.hasPrefix("Verified new document"), let created = surface.target,
            !CFEqual(created.ax, originalTask.ax), try contents(created) == "An isolated document.",
            try contents(originalTask) == "Original fixture document.",
            try contents(unrelated) == "Private sentinel: must remain untouched." else {
            throw LiveError("New document isolation failed.")
        }
        log("FIXTURE new document verified \(creationTime)")
        let validationStart = ContinuousClock.now
        for _ in 0..<100 { _ = try surface.validate() }
        log("FIXTURE 100 live window validations \(validationStart.duration(to: .now))")
        let controller = UniversalController(surface)
        let view = try await controller.observe(goal: "Revise the current document")
        guard let index = view.targets.firstIndex(where: { $0.node.role == "AXTextArea" }) else { throw LiveError("No fixture editor.") }
        let stale = AgentDecision(op: .type, target: String(index + 1), text: "STALE WRITE", progress: "")
        var dispatched = 0
        surface.onDispatch = { dispatched += 1 }
        func rejectStale() async throws {
            var rejected = false
            do {
                _ = try await controller.execute(stale, in: view, check: {})
            } catch { rejected = true }
            guard rejected, dispatched == 0, try contents(created) == "An isolated document.",
                try contents(unrelated) == "Private sentinel: must remain untouched." else {
                throw LiveError("A stale action was accepted or modified a fixture window.")
            }
        }
        try await raise(unrelated)
        try await rejectStale()
        log("FIXTURE same-app window switch blocked before dispatch")
        let other = try await launch(secondary)
        var secondWindow: DesktopWindow?
        for _ in 0..<30 {
            secondWindow = try? window(other, named: "Task fixture")
            if secondWindow != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let otherTask = secondWindow else { throw LiveError("The second fixture did not open.") }
        try await raise(otherTask)
        try await rejectStale()
        guard try contents(otherTask) == "Original fixture document." else { throw LiveError("Cross-app sentinel changed.") }
        log("FIXTURE cross-app switch blocked before dispatch")
        try await raise(created)
        let fresh = try await controller.observe(goal: "Revise the current document")
        guard let editor = fresh.targets.firstIndex(where: { $0.node.role == "AXTextArea" }) else { throw LiveError("No verified document editor.") }
        let revised = AgentDecision(op: .type, target: String(editor+1), text: "Corrected isolated document.", progress: "")
        let revisedStart = ContinuousClock.now
        _ = try await controller.execute(revised, in: fresh, check: {})
        guard try contents(created) == revised.text, try contents(unrelated) == "Private sentinel: must remain untouched.",
            try contents(otherTask) == "Original fixture document." else { throw LiveError("Verified revision isolation failed.") }
        log("FIXTURE resumed original document and verified revision \(revisedStart.duration(to: .now))")
    }
}
