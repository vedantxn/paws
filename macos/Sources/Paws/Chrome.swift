import AppKit
import ApplicationServices
import CoreImage
import ScreenCaptureKit

// Only one current image is retained. JPEG encoding happens on demand.
final class Frames: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var latest: (CVPixelBuffer, ContinuousClock.Instant)?
    private let context = CIContext()
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if let buffer = sample.imageBuffer { lock.withLock { latest = (buffer, .now) } }
    }
    func jpeg(maxAge: Duration = .seconds(2)) -> Data? {
        guard let (image, captured) = lock.withLock({ latest }), captured.duration(to: .now) < maxAge else { return nil }
        return context.jpegRepresentation(
            of: CIImage(cvPixelBuffer: image), colorSpace: CGColorSpaceCreateDeviceRGB())
    }
}

func axValue(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &v) == .success ? v : nil
}
func axWindow(_ pid: pid_t, browser: String = "Chrome") throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.35)
    guard let value = axValue(app, "AXFocusedWindow"), CFGetTypeID(value) == AXUIElementGetTypeID() else {
        if !AXIsProcessTrusted() { throw LiveError("Allow Accessibility for Paws in System Settings.") }
        throw LiveError("No focused \(browser) window is available yet.")
    }
    return value as! AXUIElement
}
private func bounds(_ element: AXUIElement) -> CGRect {
    var p = CGPoint.zero
    var s = CGSize.zero
    if let x = axValue(element, "AXPosition"), CFGetTypeID(x) == AXValueGetTypeID() {
        AXValueGetValue(x as! AXValue, .cgPoint, &p)
    }
    if let x = axValue(element, "AXSize"), CFGetTypeID(x) == AXValueGetTypeID() {
        AXValueGetValue(x as! AXValue, .cgSize, &s)
    }
    return CGRect(origin: p, size: s)
}

private struct ElementRef: @unchecked Sendable {
    let ax: AXUIElement
}
struct Page: @unchecked Sendable {
    let url: String
    let items: [Candidate]
    fileprivate let nodes: [ElementRef]
    fileprivate let window: ElementRef

    func element(for candidate: Candidate) -> AXUIElement? {
        guard let index = items.firstIndex(of: candidate), nodes.indices.contains(index) else { return nil }
        return nodes[index].ax
    }

    #if REPLAY
        static func fixture(_ url: String, _ items: [Candidate]) -> Page {
            Page(url: url, items: items, nodes: [], window: ElementRef(ax: AXUIElementCreateSystemWide()))
        }
    #endif
    static func inspect(_ pid: pid_t, url: String, until deadline: ContinuousClock.Instant, target: DesktopWindow? = nil) throws -> Page {
        let window = try target?.ax ?? axWindow(pid)
        let viewport = bounds(window)
        var entries = [Candidate]()
        var nodes = [ElementRef]()
        var visited = 0
        let search = Navigation.isSearch(url)
        var adSection = false
        var exhausted = false
        var results = 0
        func walk(_ element: AXUIElement, web: Bool, depth: Int, heading: Bool) -> (String, Bool) {
            guard depth < 65, visited < 6500, !Task.isCancelled, ContinuousClock.now < deadline else {
                exhausted = true
                return ("", false)
            }
            visited += 1
            let role = axValue(element, "AXRole") as? String ?? ""
            let inside = web || role == "AXWebArea"
            if role == "AXWebArea", web { return ("", false) }
            let first = entries.count
            var head = role == "AXHeading"
            var label = ""
            if inside && ["AXLink", "AXHeading", "AXStaticText", "AXImage"].contains(role) {
                for key in ["AXTitle", "AXValue", "AXDescription"] {
                    if let text = axValue(element, key) as? String, !text.isEmpty {
                        label = String(text.prefix(180))
                        break
                    }
                }
            }
            if role != "AXStaticText", let children = axValue(element, "AXChildren") as? [AXUIElement] {
                for child in children {
                    if Task.isCancelled || exhausted || results >= 16 { break }
                    let (text, h) = walk(
                        child, web: inside, depth: depth + 1, heading: heading || role == "AXHeading")
                    if h { head = true }
                    if label.isEmpty || (role == "AXLink" && h) { label = text }
                }
            }
            if inside && !label.isEmpty && ["AXLink", "AXHeading", "AXStaticText"].contains(role) {
                let u = role == "AXLink" ? (axValue(element, "AXURL") as? URL)?.absoluteString : nil
                if role != "AXLink" || (u.map(Navigation.allowed) ?? false) {
                    var source: String?
                    if search {
                        if role == "AXHeading" {
                            if label.cleaned.matches("^(sponsored|ads|sponsored results|advertisements)$") { adSection = true }
                            if label.cleaned.matches("^(web results|search results|organic results)$") { adSection = false }
                        }
                        if role == "AXLink" && (head || heading) {
                            for text in entries[first...].map(\.title) where text.hasPrefix("https://") {
                                if let host = URL(string: String(text.prefix { !$0.isWhitespace }))?.host {
                                    source = host.lowercased()
                                    break
                                }
                            }
                            if source == nil, let u, let host = URL(string: Navigation.unwrapped(u) ?? u)?.host,
                                Navigation.external(host) { source = host.lowercased() }
                        }
                    }
                    entries.append(
                        Candidate(
                            title: label, url: u, heading: head || heading,
                            visible: viewport.intersects(bounds(element)), sourceHost: source,
                            promoted: search && (adSection || entries[first...].contains { $0.title.cleaned == "sponsored" })))
                    nodes.append(ElementRef(ax: element))
                    if let source, !adSection, Navigation.external(source) { results += 1 }
                }
            }
            return (label, head)
        }
        _ = walk(window, web: false, depth: 0, heading: false)
        try Task.checkCancellation()
        if search {
            for i in entries.indices where entries[i].sourceHost != nil {
                let text = entries.dropFirst(i + 1).prefix(8).prefix { !$0.heading && $0.url == nil }
                entries[i].snippet = String(text.map(\.title).joined(separator: " ").prefix(140))
            }
        }
        return Page(url: url, items: entries, nodes: nodes, window: ElementRef(ax: window))
    }
}

@MainActor
protocol Browsing: AnyObject {
    var opened: Bool { get }
    var onMessage: (String) -> Void { get set }
    func open() throws
    func current() throws -> String
    func navigate(_ url: String, from expected: String) throws
    func page(until deadline: ContinuousClock.Instant) async throws -> Page
    func choose(_ item: Candidate, on page: Page) throws
    func revealed(_ item: Candidate, on page: Page) throws -> Bool
    func bringIntoView(_ item: Candidate, on page: Page) async throws
    func image() async -> Data?
    func scroll(_ direction: Int) async throws
    func loading() throws -> Bool
    func back() throws
    func stopFrames()
    func close()
}
extension Browsing {
    func page() async throws -> Page { try await page(until: .now + .seconds(4)) }
    func loading() throws -> Bool { false }
    func stopFrames() {}
    func revealed(_ item: Candidate, on page: Page) throws -> Bool { true }
    func bringIntoView(_ item: Candidate, on page: Page) async throws {
        guard try revealed(item, on: page) else { throw LiveError("That text isn’t visible.") }
    }
}

@MainActor
final class Chrome: Browsing {
    static let bundle = "com.google.Chrome"
    private var windowID = "", tabID = ""
    private var pid: pid_t = 0
    private var stream: SCStream?
    private var frames: Frames?
    private var capture: Task<Void, Never>?
    var opened: Bool { !windowID.isEmpty }
    var onMessage: (String) -> Void = { _ in }

    // All scripts are fixed commands. No page text or model-generated script is executed.
    private func run(_ statements: String) throws -> String {
        var error: NSDictionary?
        let code = """
            with timeout of 3 seconds
              tell application id "com.google.Chrome"
                \(statements)
              end tell
            end timeout
            """
        guard let script = NSAppleScript(source: code) else { throw LiveError("Couldn’t create the Chrome command.") }
        let response = script.executeAndReturnError(&error)
        if let error {
            if error[NSAppleScript.errorNumber] as? Int == -1743 {
                throw LiveError("Allow Chrome under Privacy & Security → Automation → Paws.")
            }
            throw LiveError(error[NSAppleScript.errorMessage] as? String ?? "Chrome did not respond.")
        }
        return response.stringValue ?? ""
    }
    private var guardScript: String {
        """
        if not frontmost then error "Return to the Paws Chrome window."
        if (count of windows) = 0 then error "Start a new Live session."
        set w to front window
        if (id of w as text) is not "\(windowID)" then error "Return to the Paws Chrome window."
        set t to active tab of w
        if (id of t as text) is not "\(tabID)" then error "Return to the original Paws tab."
        """
    }
    func open() throws {
        if opened {
            _ = try current()
            return
        }
        guard AXIsProcessTrusted() else {
            throw LiveError("Enable Paws in Privacy & Security → Accessibility, then try again.")
        }
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundle) != nil else {
            throw LiveError("Install Google Chrome to browse.")
        }
        let parts = try run(
            """
            set w to make new window
            activate
            return (id of w as text) & "|" & (id of active tab of w as text)
            """
        ).components(separatedBy: "|")
        guard parts.count == 2, parts.allSatisfy({ Int64($0) != nil }),
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).first
        else { throw LiveError("Couldn’t identify the new Chrome window.") }
        windowID = parts[0]
        tabID = parts[1]
        pid = app.processIdentifier
        AXUIElementSetAttributeValue(
            AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        observeFrames()
    }
    private func observeFrames() {
        guard stream == nil, capture == nil, CGPreflightScreenCaptureAccess() else {
            return
        }
        capture = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
                try await self?.startCapture()
            } catch {
                if !Task.isCancelled {
                    self?.capture = nil
                    self?.onMessage("Vision unavailable · \(error.localizedDescription)")
                }
            }
        }
    }
    private func startCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        _ = try current()
        let rect = bounds(try axWindow(pid))
        // SCShareableContent returns windows in no guaranteed order. Identify the
        // frontmost Chrome window in the system z-order, then verify its bounds.
        let z = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        let id =
            z?.first {
                ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
            }?[kCGWindowNumber as String] as? UInt32
        guard let w = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == pid }),
            rect.insetBy(dx: -8, dy: -8).contains(w.frame), w.frame.width > 0
        else { throw LiveError("Cannot identify the capture window.") }
        let config = SCStreamConfiguration()
        config.width = 960
        config.height = max(2, Int(w.frame.height * 960 / w.frame.width))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        config.queueDepth = 3
        config.showsCursor = false
        let stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: w), configuration: config, delegate: nil)
        let frames = Frames()
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: DispatchQueue(label: "paws.frames"))
        try await stream.startCapture()
        if Task.isCancelled {
            try? await stream.stopCapture()
            return
        }
        self.frames = frames
        self.stream = stream
        onMessage("Window capture ready · 5 fps")
    }
    func image() async -> Data? {
        if (try? current()) != nil { observeFrames() }
        let f = frames
        return await Task.detached { f?.jpeg() }.value
    }
    func current() throws -> String {
        guard opened, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw LiveError("Return to the Paws Chrome window.")
        }
        return try run(guardScript + "\nreturn URL of t")
    }
    func isUserInteraction(_ event: NSEvent) -> Bool {
        guard opened, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            let window = try? axWindow(pid)
        else { return false }
        if event.type == .keyDown { return true }
        guard let position = event.cgEvent?.location else { return false }
        return bounds(window).contains(position)
    }
    private func checked(_ expected: String) throws -> String {
        guard try current() == expected else { throw LiveError("The page changed. Please repeat that.") }
        return guardScript + "\nif URL of t is not \"\(escaped(expected))\" then error \"Page changed.\"\n"
    }
    private func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
    func navigate(_ url: String, from expected: String) throws {
        guard Navigation.allowed(url) else { throw LiveError("I can only open public HTTPS pages.") }
        _ = try run(checked(expected) + "set URL of t to \"\(escaped(url))\"")
    }
    func loading() throws -> Bool {
        try run(guardScript + "\nreturn loading of t as text") == "true"
    }
    func page(until deadline: ContinuousClock.Instant) async throws -> Page {
        let url = try current()
        let pid = self.pid
        guard Navigation.allowed(url) else { throw LiveError("Start with a public search.") }
        let task = Task.detached(priority: .userInitiated) { try Page.inspect(pid, url: url, until: deadline) }
        let p = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard try current() == url else { throw LiveError("Page changed while reading.") }
        return p
    }
    func choose(_ item: Candidate, on page: Page) throws {
        guard let i = page.items.firstIndex(of: item), try current() == page.url,
            CFEqual(try axWindow(pid), page.window.ax)
        else { throw LiveError("Target changed. Please repeat that.") }
        let node = page.nodes[i].ax
        if let url = item.url {
            guard (axValue(node, "AXURL") as? URL)?.absoluteString == url else { throw LiveError("That link moved.") }
            if Navigation.wrappedResult(url) {
                guard Navigation.isSearch(page.url), !Navigation.organic([item]).isEmpty,
                    AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
                else { throw LiveError("Chrome couldn’t open that Google result.") }
            } else {
                try navigate(item.destination ?? url, from: page.url)
            }
        } else {
            guard axValue(node, "AXRole") != nil else { throw LiveError("That heading moved.") }
            if try !revealed(item, on: page) {
                _ = AXUIElementPerformAction(node, "AXScrollToVisible" as CFString)
            }
        }
    }
    func back() throws { _ = try run(checked(current()) + "go back t") }
    func revealed(_ item: Candidate, on page: Page) throws -> Bool {
        guard let i = page.items.firstIndex(of: item), try current() == page.url,
            CFEqual(try axWindow(pid), page.window.ax) else { return false }
        let rect = bounds(page.nodes[i].ax)
        return !rect.isEmpty && contentBounds(page).intersects(rect)
    }
    func bringIntoView(_ item: Candidate, on page: Page) async throws {
        guard let i = page.items.firstIndex(of: item) else { throw LiveError("That text changed.") }
        let node = page.nodes[i].ax
        if try revealed(item, on: page) { return }
        try await Task.sleep(for: .milliseconds(220))
        for _ in 0..<6 {
            try Task.checkCancellation()
            guard try current() == page.url, CFEqual(try axWindow(pid), page.window.ax) else {
                throw LiveError("The page changed before I could show that text.")
            }
            if try revealed(item, on: page) { return }
            let frame = bounds(node)
            guard !frame.isEmpty else { throw LiveError("That text moved.") }
            try await scroll(frame.midY < contentBounds(page).midY ? 1 : -1)
            try await Task.sleep(for: .milliseconds(200))
        }
        guard try revealed(item, on: page) else { throw LiveError("Couldn’t bring that text into view.") }
    }
    private func contentBounds(_ page: Page) -> CGRect {
        var rect = bounds(page.window.ax)
        rect.origin.y += min(115, rect.height * 0.25)
        rect.size.height -= min(115, rect.height * 0.25)
        return rect
    }
    func scroll(_ direction: Int) async throws {
        let snapshot = try await page()
        let rect = contentBounds(snapshot)
        let anchors = snapshot.items.indices.compactMap { i -> (AXUIElement, CGFloat)? in
            guard snapshot.items[i].visible else { return nil }
            let node = snapshot.nodes[i].ax
            let frame = bounds(node)
            guard !frame.isEmpty, rect.intersects(frame) else { return nil }
            return (node, frame.midY)
        }
        guard !anchors.isEmpty else { throw LiveError("I can’t measure this page’s scroll position.") }
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard try current() == snapshot.url, CFEqual(try axWindow(pid), snapshot.window.ax) else {
                throw LiveError("Page changed before scrolling.")
            }
            if attempt == 0 {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: Int32(direction * 450), wheel2: 0, wheel3: 0) else { throw LiveError("Cannot scroll this window.") }
                event.location = CGPoint(x: rect.midX, y: rect.midY)
                DesktopAX.markSynthetic(event)
                event.postToPid(pid)
            } else {
                let app = AXUIElementCreateApplication(pid)
                guard let focused = axValue(app, "AXFocusedUIElement"),
                    CFGetTypeID(focused) == AXUIElementGetTypeID(),
                    let role = axValue(focused as! AXUIElement, "AXRole") as? String,
                    ["AXWebArea", "AXGroup", "AXLink", "AXStaticText", "AXHeading", "AXButton"].contains(role)
                else { throw LiveError("Focus the page to scroll.") }
                let key: CGKeyCode = direction > 0 ? 116 : 121
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false),
                    try current() == snapshot.url else { throw LiveError("Page changed before scrolling.") }
                for event in [down, up] {
                    event.flags = []
                    DesktopAX.markSynthetic(event)
                    event.postToPid(pid)
                }
            }
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(90))
                guard try current() == snapshot.url else { throw LiveError("Page changed while scrolling.") }
                var moved = 0
                for (node, y) in anchors {
                    let frame = bounds(node)
                    if !frame.isEmpty && (frame.midY - y) * CGFloat(direction) > 10 { moved += 1 }
                    if moved >= min(2, anchors.count) { return }
                }
            }
        }
        throw LiveError("The page didn’t move. It may be at the edge.")
    }
    func stopFrames() {
        capture?.cancel()
        capture = nil
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
        frames = nil
    }
    func close() {
#if LIVE_TRIAL
        // Never close a user's window or a trial window they have taken over.
        if opened, (try? current()) != nil {
            _ = try? run(guardScript + "\nif (count of tabs of w) is 1 then close w")
        }
#endif
        stopFrames()
        windowID = ""
        tabID = ""
    }
}
