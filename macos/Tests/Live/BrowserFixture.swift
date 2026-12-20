import AppKit
import ApplicationServices
import Carbon

extension Integration {
    @MainActor static func browserFixture() async throws {
        let browser = DesktopApp.safari
        let previousForeground = NSWorkspace.shared.frontmostApplication
        let previouslyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundle)
        let surface = DesktopSurface()
        var created: DesktopWindow?
        var former: [AXUIElement] = []
        var browserPID: pid_t?
        defer {
            if let pid = browserPID, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                let focused = try? axWindow(pid, browser: browser.name)
                if let window = created?.ax ?? focused, !former.contains(where: { CFEqual($0, window) }),
                    let close = DesktopAX.element(window, "AXCloseButton") { try? DesktopAX.press(close) }
                if previouslyRunning.isEmpty { NSRunningApplication(processIdentifier: pid)?.terminate() }
                previousForeground?.activate()
            }
            surface.clear()
        }
        try await surface.open(browser)
        let original = try surface.validate()
        browserPID = original.pid
        former = axValue(AXUIElementCreateApplication(original.pid), "AXWindows") as? [AXUIElement] ?? [original.ax]
        let transition = surface.beginTransition()
        do {
            try DesktopAX.key(UInt16(kVK_ANSI_N), flags: .maskCommand, pid: original.pid)
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(100))
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid else { throw LiveError("Safari lost focus.") }
                guard let next = try? surface.focusedWindow(in: original, transition: transition) else { continue }
                if !former.contains(where: { CFEqual($0, next.ax) }) {
                    try surface.adopt(next, transition: transition)
                    created = next
                    break
                }
            }
            surface.endTransition(transition)
        } catch {
            surface.endTransition(transition)
            throw error
        }
        guard let window = created else { throw LiveError("Safari did not create an isolated window.") }
        let query = "NASA James Webb Space Telescope"
        guard let url = URL(string: Navigation.searchURL(query)) else { throw LiveError("Invalid test search.") }
        let start = ContinuousClock.now
        let receipt = try await surface.navigate(url, in: window, check: {})
        let state = try await surface.snapshot()
        guard CFEqual(state.target.ax, window.ax),
            let web = state.nodes.first(where: { $0.role == "AXWebArea" }),
            let address = DesktopAX.url(web.ax), Navigation.isSearch(address.absoluteString),
            Navigation.formQuery("q", in: address) == query,
            receipt.hasPrefix("Browser navigation verified:") else {
            throw LiveError("The isolated Google search did not reach the requested results.")
        }
        log("BROWSER Google search and intended Safari window verified \(start.duration(to: .now))")
        let linkStart = ContinuousClock.now
        _ = try await surface.interface(browser, request: "open the NASA result", choose: { candidates in
            candidates.firstIndex { candidate in
                let host = candidate.sourceHost ?? candidate.destination.flatMap { URL(string: $0)?.host } ?? ""
                return host == "nasa.gov" || host.hasSuffix(".nasa.gov")
            }
        })
        let result = try await surface.snapshot()
        guard CFEqual(result.target.ax, window.ax), let document = result.nodes.first(where: { $0.role == "AXWebArea" }),
            let host = DesktopAX.url(document.ax)?.host,
            host == "nasa.gov" || host.hasSuffix(".nasa.gov") else {
            throw LiveError("The Google result did not open the verified NASA source in the test window.")
        }
        log("BROWSER source link and intended Safari window verified \(linkStart.duration(to: .now))")
    }
}
