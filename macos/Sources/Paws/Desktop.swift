import AppKit
import ApplicationServices
import Carbon
import ScreenCaptureKit

struct DesktopApp: Equatable, Hashable, Sendable {
    let bundle: String
    let name: String
    var rawValue: String { name.cleaned.replacingOccurrences(of: " ", with: "") }
    static let whatsapp = DesktopApp(bundle: "net.whatsapp.WhatsApp", name: "WhatsApp")
    static let safari = DesktopApp(bundle: "com.apple.Safari", name: "Safari")
    static let finder = DesktopApp(bundle: "com.apple.finder", name: "Finder")
    static let textedit = DesktopApp(bundle: "com.apple.TextEdit", name: "TextEdit")

    #if LIVE_TRIAL
    static let fixtureApplications: [(DesktopApp, URL)] = {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--fixture-apps"), args.indices.contains(index + 2) else { return [] }
        return args[(index + 1)...(index + 2)].compactMap { path in
            let url = URL(fileURLWithPath: path)
            guard let bundle = Bundle(url: url), let identity = bundle.bundleIdentifier,
                identity.hasPrefix("com.vedantxn.paws.fixture.") else { return nil }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
            return (DesktopApp(bundle: identity, name: name), url)
        }
    }()
    #endif

    @MainActor static func applicationURL(for bundle: String) -> URL? {
        #if LIVE_TRIAL
        if let fixture = fixtureApplications.first(where: { $0.0.bundle == bundle }) { return fixture.1 }
        #endif
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
    }

    // Enumerate local application bundles once per process. Names come from the
    // actual install, so new applications do not require an adapter.
    static let allCases: [DesktopApp] = {
        #if LIVE_TRIAL
        if CommandLine.arguments.contains("--fixture-workflows") {
            return fixtureApplications.map(\.0).sorted { $0.name.count > $1.name.count }
        }
        #endif
        var apps = [whatsapp, safari, finder, textedit]
        let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications").path]
        for root in roots {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url)?.bundleIdentifier,
                    !apps.contains(where: { $0.bundle == bundle }) else { continue }
                apps.append(DesktopApp(bundle: bundle, name: url.deletingPathExtension().lastPathComponent))
            }
        }
        #if LIVE_TRIAL
        apps.append(contentsOf: fixtureApplications.map(\.0))
        #endif
        return apps.sorted { $0.name.count > $1.name.count }
    }()

    static func matchOpening(_ clause: String) -> (DesktopApp, String)? {
        let command = clause.sub(#"^(?:and then|then|next|after that|actually|instead) "#)
        let remainder = command.sub(#"^(?:open|launch|switch to|go to|check) (?:my )?"#)
        guard remainder != command else { return nil }
        for app in allCases {
            let aliases = [app.name.cleaned, app.rawValue, app.name.sub(#"([a-z])([A-Z])"#, "$1 $2").cleaned]
            for alias in aliases where remainder == alias || remainder.hasPrefix(alias + " ") {
                return (app, String(remainder.dropFirst(alias.count)).trimmingCharacters(in: .whitespaces))
            }
        }
        // Resolve only a unique, closely matching phonetic spelling of a
        // named installed app. Speech may transcribe a name such as Cedar
        // as Seater; an ambiguous name must remain unresolved.
        let boundary = remainder.range(of: #"\b(?:and then|and|then) (?:create|make|start|write|read|search|find|select|open|calculate|compute|draft|show|check|go)\b"#, options: .regularExpression)
        let requested = boundary.map { String(remainder[..<$0.lowerBound]).trimmingCharacters(in: .whitespaces) } ?? remainder
        let tail = boundary.map { String(remainder[$0.lowerBound...]) } ?? ""
        guard !requested.isEmpty, requested.count <= 70 else { return nil }
        let phonetic = namePhonetics(requested)
        let matches = allCases.filter { app in
            let name = app.name.cleaned
            let words = Set(requested.split(separator: " "))
            let sharedWord = words.count > 1 && !words.isDisjoint(with: Set(name.split(separator: " ")))
            let threshold = sharedWord ? min(4, requested.count / 3) : max(1, min(3, requested.count / 4))
            return namePhonetics(name) == phonetic &&
                spellingDistance(requested, name) <= threshold
        }
        guard matches.count == 1, let app = matches.first else { return nil }
        return (app, tail)
    }

    private static func namePhonetics(_ name: String) -> [String] {
        name.cleaned.split(separator: " ").map { word in
            let spelling = String(word).sub(#"^c(?=[eiy])"#, "s").sub(#"^g(?=[eiy])"#, "j")
                .sub(#"ph"#, "f").sub(#"ck"#, "k")
            guard let first = spelling.first else { return "" }
            func code(_ letter: Character) -> String {
                if "bfpv".contains(letter) { return "1" }
                if "cgjkqsxz".contains(letter) { return "2" }
                if "dt".contains(letter) { return "3" }
                if letter == "l" { return "4" }
                if "mn".contains(letter) { return "5" }
                if letter == "r" { return "6" }
                return ""
            }
            var previous = code(first)
            var digits = ""
            for letter in spelling.dropFirst() {
                let next = code(letter)
                if !next.isEmpty, next != previous { digits += next }
                previous = next
            }
            return String(first) + digits
        }
    }

    private static func spellingDistance(_ first: String, _ second: String) -> Int {
        let target = Array(second)
        var row = Array(0...target.count)
        for (index, letter) in first.enumerated() {
            var next = [index + 1]
            for (column, other) in target.enumerated() {
                next.append(min(row[column+1] + 1, next[column] + 1, row[column] + (letter == other ? 0 : 1)))
            }
            row = next
        }
        return row.last ?? first.count
    }
}

struct DesktopWindow: @unchecked Sendable {
    let app: DesktopApp
    let pid: pid_t
    let ax: AXUIElement
}

struct DesktopNode: @unchecked Sendable {
    let ax: AXUIElement
    let role: String
    let subrole: String
    let identifier: String
    let title: String
    let description: String
    let help: String
    let value: String
    let enabled: Bool
    let selected: Bool

    var label: String {
        [title, description, help, value].first(where: { !$0.isEmpty }) ?? ""
    }
    var names: [String] { [title, description, help, identifier, value].filter { !$0.isEmpty } }
    func named(_ name: String) -> Bool { names.contains { $0.cleaned == name.cleaned } }
    var secure: Bool { subrole.localizedCaseInsensitiveContains("secure") }
    var editable: Bool { ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) && !secure }
}

struct DesktopSnapshot: @unchecked Sendable {
    let target: DesktopWindow
    let nodes: [DesktopNode]
    let capturedAt: ContinuousClock.Instant
}

final class SyntheticInputLedger: @unchecked Sendable {
    static let shared = SyntheticInputLedger()
    private struct Entry {
        let kind: CGEventType
        let key: Int64
        let flags: UInt64
        let location: CGPoint
        let scroll: Int64
        let at: ContinuousClock.Instant
    }
    private let lock = NSLock()
    private var pending: [Entry] = []
    private let modifierMask = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskShift.rawValue

    func record(_ event: CGEvent) {
        guard [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].contains(event.type) else { return }
        let entry = Entry(kind: event.type, key: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags.rawValue & modifierMask,
            location: event.location, scroll: event.getIntegerValueField(.scrollWheelEventDeltaAxis1), at: .now)
        lock.withLock {
            pending.removeAll { $0.at.duration(to: .now) > .milliseconds(180) }
            pending.append(entry)
        }
    }

    func isSynthetic(_ event: NSEvent) -> Bool {
        guard let raw = event.cgEvent else { return false }
        let source = raw.getIntegerValueField(.eventSourceUnixProcessID)
        let tagged = raw.getIntegerValueField(.eventSourceUserData) == DesktopAX.sourceTag || source == Int64(ProcessInfo.processInfo.processIdentifier)
        return lock.withLock {
            pending.removeAll { $0.at.duration(to: .now) > .milliseconds(180) }
            let match = pending.firstIndex { item in
                guard item.kind == raw.type else { return false }
                if raw.type == .keyDown {
                    return item.key == Int64(event.keyCode) && item.flags == (raw.flags.rawValue & modifierMask)
                }
                if raw.type == .scrollWheel { return item.scroll == raw.getIntegerValueField(.scrollWheelEventDeltaAxis1) }
                return abs(item.location.x - raw.location.x) < 4 && abs(item.location.y - raw.location.y) < 4
            }
            if tagged || source == 0, let match { pending.remove(at: match); return true }
            return tagged
        }
    }
}

enum DesktopAX {
    static let sourceTag: Int64 = 0x5041_5753

    // AppKit global monitors can reconstruct CGEvents and lose the custom
    // source tag. Record only the exact events Paws is about to dispatch.
    static func markSynthetic(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: sourceTag)
        SyntheticInputLedger.shared.record(event)
    }

    static func element(_ object: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = axValue(object, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func scan(_ target: DesktopWindow, limit: Int = 1000) throws -> DesktopSnapshot {
        let start = ContinuousClock.now
        let until = start + .milliseconds(1250)
        var nodes: [DesktopNode] = []
        var stack: [(AXUIElement, Int)] = [(target.ax, 0)]
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        while let (element, depth) = stack.popLast(), nodes.count < limit, ContinuousClock.now < until {
            try Task.checkCancellation()
            guard depth < 36 else { continue }
            let role = axValue(element, "AXRole") as? String ?? ""
            let subrole = axValue(element, "AXSubrole") as? String ?? ""
            if subrole.localizedCaseInsensitiveContains("secure") { continue }
            let attrs = ["AXTitle", "AXDescription", "AXHelp", "AXIdentifier", "AXValue", "AXEnabled", "AXSelected"]
            var fetched: CFArray?
            let result = AXUIElementCopyMultipleAttributeValues(element, attrs as CFArray, [], &fetched)
            let values = result == .success ? (fetched as? [Any] ?? []) : []
            func get(_ i: Int) -> Any? {
                if values.indices.contains(i) { return values[i] }
                return axValue(element, attrs[i])
            }
            func string(_ i: Int) -> String { String((get(i) as? String ?? "").prefix(1800)) }
            nodes.append(DesktopNode(ax: element, role: role, subrole: subrole, identifier: string(3),
                title: string(0), description: string(1), help: string(2), value: string(4),
                enabled: (get(5) as? Bool) ?? true, selected: (get(6) as? Bool) ?? false))
            if !["AXStaticText", "AXImage"].contains(role) {
                var children = axValue(element, "AXChildren") as? [AXUIElement] ?? []
                if ["AXScrollArea", "AXUnknown", "AXLayoutArea", "AXGroup"].contains(role) {
                    // Some custom canvases publish their embedded controls
                    // through the contents or navigation-order attributes.
                    for attribute in ["AXContents", "AXChildrenInNavigationOrder"] {
                        let additional = axValue(element, attribute) as? [AXUIElement] ?? []
                        for child in additional where !children.contains(where: { CFEqual($0, child) }) {
                            children.append(child)
                        }
                    }
                }
                stack.append(contentsOf: children.prefix(300).reversed().map { ($0, depth + 1) })
            }
        }
        return DesktopSnapshot(target: target, nodes: nodes, capturedAt: start)
    }

    static func press(_ node: AXUIElement) throws {
        try Task.checkCancellation()
        guard AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else {
            throw LiveError("The app did not activate that control.")
        }
    }

    static func key(_ code: CGKeyCode, flags: CGEventFlags = [], pid: pid_t) throws {
        try Task.checkCancellation()
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: code, keyDown: down) else {
                throw LiveError("macOS could not create the keyboard event.")
            }
            e.flags = flags
            markSynthetic(e)
            e.postToPid(pid)
        }
    }

    @MainActor static func click(_ rect: CGRect, in window: CGRect, pid: pid_t, expected: AXUIElement? = nil) throws {
        try Task.checkCancellation()
        guard !rect.isEmpty, !window.isEmpty,
            window.contains(CGPoint(x: rect.midX, y: rect.midY)),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw LiveError("The visual control is no longer in the selected window.")
        }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
            let hit else { throw LiveError("I couldn't verify the control under the pointer.") }
        var actual: pid_t = 0
        guard AXUIElementGetPid(hit, &actual) == .success, actual == pid else {
            throw LiveError("Another app covers the intended control.")
        }
        if let expected {
            var node: AXUIElement? = hit
            var matched = false
            for _ in 0..<12 {
                guard let item = node else { break }
                if CFEqual(item, expected) { matched = true; break }
                node = DesktopAX.element(item, "AXParent")
            }
            guard matched else { throw LiveError("The visible target changed.") }
        }
        for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left) else {
                throw LiveError("Could not create mouse event.")
            }
            markSynthetic(event)
            event.post(tap: .cghidEventTap)
        }
    }

    static func frame(_ node: AXUIElement) -> CGRect {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let p = axValue(node, "AXPosition"), let s = axValue(node, "AXSize"),
            CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
            AXValueGetValue(p as! AXValue, .cgPoint, &origin),
            AXValueGetValue(s as! AXValue, .cgSize, &size) else { return .null }
        return CGRect(origin: origin, size: size)
    }

    static func agentKey(_ value: String, pid: pid_t) throws {
        let keys: [String: Int] = ["n": kVK_ANSI_N, "t": kVK_ANSI_T, "l": kVK_ANSI_L, "f": kVK_ANSI_F,
            "a": kVK_ANSI_A, "c": kVK_ANSI_C, "s": kVK_ANSI_S, "escape": kVK_Escape, "tab": kVK_Tab,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "pageup": kVK_PageUp, "pagedown": kVK_PageDown, "home": kVK_Home, "end": kVK_End, "return": kVK_Return,
            "o": kVK_ANSI_O, "d": kVK_ANSI_D, "h": kVK_ANSI_H, "g": kVK_ANSI_G, "z": kVK_ANSI_Z, "b": kVK_ANSI_B, "i": kVK_ANSI_I, "u": kVK_ANSI_U]
        let parts = value.lowercased().split(separator: "+").map(String.init)
        guard let name = parts.last, let code = keys[name] else { throw LiveError("Unsupported keyboard action.") }
        var flags: CGEventFlags = []
        if parts.contains("cmd") { flags.insert(.maskCommand) }
        if parts.contains("shift") { flags.insert(.maskShift) }
        try key(UInt16(code), flags: flags, pid: pid)
    }

    @MainActor static func agentKeypad(_ text: String, pid: pid_t) throws {
        let keys: [Character: Int] = ["0": kVK_ANSI_Keypad0, "1": kVK_ANSI_Keypad1, "2": kVK_ANSI_Keypad2, "3": kVK_ANSI_Keypad3, "4": kVK_ANSI_Keypad4, "5": kVK_ANSI_Keypad5, "6": kVK_ANSI_Keypad6, "7": kVK_ANSI_Keypad7, "8": kVK_ANSI_Keypad8, "9": kVK_ANSI_Keypad9, "+": kVK_ANSI_KeypadPlus, "-": kVK_ANSI_KeypadMinus, "*": kVK_ANSI_KeypadMultiply, "×": kVK_ANSI_KeypadMultiply, "/": kVK_ANSI_KeypadDivide, "÷": kVK_ANSI_KeypadDivide, "=": kVK_ANSI_KeypadEquals, ".": kVK_ANSI_KeypadDecimal]
        for character in text {
            guard let code = keys[character], NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw LiveError("The keypad lost focus.") }
            try key(UInt16(code), pid: pid)
        }
    }

    @MainActor static func drag(from: CGRect, to: CGRect, in window: CGRect, pid: pid_t) throws {
        let start = CGPoint(x: from.midX, y: from.midY), end = CGPoint(x: to.midX, y: to.midY)
        guard window.contains(start), window.contains(end), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw LiveError("Drag endpoints changed.") }
        for point in [start, end] {
            var hit: AXUIElement?
            var owner: pid_t = 0
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
                let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else { throw LiveError("Drag endpoint is covered.") }
        }
        try Task.checkCancellation()
        for (kind, point) in [(CGEventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left) else { throw LiveError("Drag unavailable.") }
            markSynthetic(event)
            event.post(tap: .cghidEventTap)
        }
    }

    static func url(_ node: AXUIElement) -> URL? {
        if let url = axValue(node, "AXURL") as? URL { return url }
        return (axValue(node, "AXURL") as? String).flatMap(URL.init(string:))
    }
}

@MainActor final class DesktopSurface {
    private(set) var target: DesktopWindow? {
        didSet { boundDocument = target.flatMap(Self.documentIdentity) }
    }
    private(set) var boundDocument: String?
    private(set) var creationGeneration = 0
    private(set) var lastCreatedDocument: DesktopWindow?

    func recordCreatedDocument(_ window: DesktopWindow) throws {
        let current = try validate()
        guard current.pid == window.pid, CFEqual(current.ax, window.ax) else {
            throw LiveError("The created document is no longer selected.")
        }
        creationGeneration += 1
        lastCreatedDocument = window
    }

    static func documentIdentity(_ window: DesktopWindow) -> String? {
        // Browsers and document-based apps can reuse one AX window for
        // multiple tabs or documents. Prefer its stable document URL.
        if let url = axValue(window.ax, "AXDocument") as? String, !url.isEmpty { return url }
        return DesktopAX.url(window.ax)?.absoluteString
    }
    private(set) var latest: DesktopSnapshot?
    var onInvalidated: () -> Void = {}
    var onDispatch: () -> Void = {}
    var onTargetRect: (CGRect) -> Void = { _ in }
    private var observation: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    private var stream: SCStream?
    private var frames: Frames?
    private var serial = 0
    private var isPasting = false
    private var transition: UUID?

    func attachForeground() throws {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
            let bundle = front.bundleIdentifier, front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            bundle != "com.apple.loginwindow", let window = try? axWindow(front.processIdentifier) else { throw LiveError("No accessible foreground window.") }
        let app = DesktopApp.allCases.first { $0.bundle == bundle } ?? DesktopApp(bundle: bundle, name: front.localizedName ?? bundle)
        guard !AgentGuard.restrictedApp(app) else { throw LiveError("This application is unavailable for autonomous desktop control.") }
        clear()
        target = DesktopWindow(app: app, pid: front.processIdentifier, ax: window)
        observe()
    }

    func navigate(_ url: URL, in original: DesktopWindow, check: () throws -> Void) async throws -> String {
        guard Navigation.allowed(url.absoluteString),
            ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac"].contains(original.app.bundle) else {
            throw LiveError("Unsupported web address.")
        }
        _ = try validate()
        let receipt = beginTransition()
        defer { endTransition(receipt) }
        // Navigate through the address field of the bound window. Asking
        // LaunchServices to open a URL may route to a different open tab.
        try check()
        onDispatch()
        try DesktopAX.key(UInt16(kVK_ANSI_L), flags: .maskCommand, pid: original.pid)
        let browser = AXUIElementCreateApplication(original.pid)
        var addressField: DesktopNode?
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(40))
            try check()
            let active = try focusedWindow(in: original, transition: receipt)
            guard CFEqual(active.ax, original.ax) else { throw LiveError("The browser window changed before navigation.") }
            guard let focus = DesktopAX.element(browser, "AXFocusedUIElement") else { continue }
            func value(_ key: String) -> String { axValue(focus, key) as? String ?? "" }
            let candidate = DesktopNode(ax: focus, role: value("AXRole"), subrole: value("AXSubrole"),
                identifier: value("AXIdentifier"), title: value("AXTitle"), description: value("AXDescription"),
                help: value("AXHelp"), value: value("AXValue"), enabled: axValue(focus, "AXEnabled") as? Bool ?? true, selected: true)
            let label = [candidate.identifier, candidate.title, candidate.description, candidate.help].joined(separator: " ").cleaned
            var ancestor = DesktopAX.element(focus, "AXParent")
            var toolbar = false
            for _ in 0..<8 {
                guard let node = ancestor else { break }
                if axValue(node, "AXRole") as? String == "AXToolbar" { toolbar = true; break }
                ancestor = DesktopAX.element(node, "AXParent")
            }
            guard candidate.editable, candidate.enabled,
                toolbar || label.matches(#"\b(?:address|smart search|url|location|omnibox)\b"#) else { continue }
            addressField = candidate
            break
        }
        guard let addressField else { throw LiveError("The selected browser address field could not be verified.") }
        try check()
        _ = try validate()
        let requested = url.absoluteString
        func addressMatches() -> Bool {
            guard let value = axValue(addressField.ax, "AXValue") as? String else { return false }
            return value == requested || "https://" + value == requested
        }
        // Safari's AXValue setter can update its visible address without
        // committing a user edit. In that browser use the verified paste path.
        if original.app == .safari || AXUIElementSetAttributeValue(addressField.ax, "AXValue" as CFString, requested as CFString) != .success || !addressMatches() {
            try await paste(requested, in: addressField, replace: axValue(addressField.ax, "AXValue") as? String ?? addressField.value)
        }
        try check()
        _ = try validate()
        guard addressMatches(), DesktopAX.element(browser, "AXFocusedUIElement").map({ CFEqual($0, addressField.ax) }) == true else {
            throw LiveError("The browser did not confirm the intended address.")
        }
        onDispatch()
        try DesktopAX.key(UInt16(kVK_Return), pid: original.pid)
        for _ in 0..<45 {
            try await Task.sleep(for: .milliseconds(180))
            try check()
            guard let landing = try? focusedWindow(in: original, transition: receipt),
                CFEqual(landing.ax, original.ax),
                let web = try await inspect(landing).nodes.first(where: { $0.role == "AXWebArea" }),
                let address = DesktopAX.url(web.ax), Navigation.allowed(address.absoluteString),
                (Navigation.sameSite(address.host ?? "", url.host ?? "") || (Navigation.isSearch(requested) && Navigation.isSearch(address.absoluteString))),
                address.path == url.path || url.path.isEmpty else { continue }
            if let query = Navigation.formQuery("q", in: url),
                Navigation.formQuery("q", in: address) != query { continue }
            try adopt(landing, transition: receipt)
            return "Browser navigation verified: \(address.absoluteString)"
        }
        #if LIVE_TRIAL
        if CommandLine.arguments.contains("--browser-fixture"),
            let landing = try? focusedWindow(in: original, transition: receipt) {
            let state = try? await inspect(landing)
            let web = state?.nodes.first { $0.role == "AXWebArea" }
            let actual = web.flatMap { DesktopAX.url($0.ax) }
            Integration.log("BROWSER landing diagnostic: web area \(web != nil) host \(actual?.host ?? "none") path \(actual?.path ?? "none") queryMatches \(actual.map { Navigation.formQuery("q", in: $0) == Navigation.formQuery("q", in: url) } ?? false)")
        }
        #endif
        throw LiveError("Browser did not confirm the requested destination.")
    }

    func open(_ app: DesktopApp, restoring window: AXUIElement? = nil, document: String? = nil) async throws {
        if let target, target.app == app, (try? validate()) != nil,
            window.map({ CFEqual($0, target.ax) }) ?? true,
            document == nil || document == boundDocument { return }
        if target != nil { clear() }
        guard AXIsProcessTrusted() else { throw LiveError("Allow Accessibility for Paws in System Settings.") }
        if let active = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundle).first {
            active.activate()
            if let window {
                let windows = axValue(AXUIElementCreateApplication(active.processIdentifier), "AXWindows") as? [AXUIElement] ?? []
                guard windows.contains(where: { CFEqual($0, window) }) else { throw LiveError("The previous document is no longer open.") }
                _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            } else if let mainWindow = DesktopAX.element(AXUIElementCreateApplication(active.processIdentifier), "AXMainWindow") {
                _ = AXUIElementPerformAction(mainWindow, kAXRaiseAction as CFString)
            }
        } else {
            guard window == nil else { throw LiveError("The previous document is no longer open.") }
            guard let url = DesktopApp.applicationURL(for: app.bundle) else {
                throw LiveError("Install \(app.name) first.")
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        var requestedFinderWindow = false
        var requestedReopen = false
        let initialForeground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for attempt in 0..<60 {
            try Task.checkCancellation()
            if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == app.bundle {
                if let focused = try? axWindow(front.processIdentifier, browser: app.name),
                    window.map({ CFEqual($0, focused) }) ?? true {
                    try await Task.sleep(for: .milliseconds(180))
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier,
                        let settled = try? axWindow(front.processIdentifier, browser: app.name),
                        window.map({ CFEqual($0, settled) }) ?? true else { continue }
                    let candidate = DesktopWindow(app: app, pid: front.processIdentifier, ax: settled)
                    guard document == nil || Self.documentIdentity(candidate) == document else {
                        throw LiveError("The previously selected document or browser tab changed.")
                    }
                    if app.bundle.hasPrefix("com.apple.iWork.") {
                        let accessibilityApplication = AXUIElementCreateApplication(front.processIdentifier)
                        if axValue(accessibilityApplication, "AXEnhancedUserInterface") as? Bool != true {
                            _ = AXUIElementSetAttributeValue(accessibilityApplication, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                        }
                    }
                    target = candidate
                    observe()
                    return
                }
                if let window {
                    if attempt.isMultiple(of: 8) {
                        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                    }
                } else if (app == .finder || app.bundle == "com.apple.iWork.Numbers" || app.bundle == "com.microsoft.Excel") && !requestedFinderWindow && attempt >= 5 {
                    try DesktopAX.key(UInt16(kVK_ANSI_N), flags: .maskCommand, pid: front.processIdentifier)
                    requestedFinderWindow = true
                }
            }
            let foreground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if window == nil, attempt >= 12, !requestedReopen, (foreground == app.bundle || foreground == initialForeground),
                let url = DesktopApp.applicationURL(for: app.bundle) {
                requestedReopen = true
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        throw LiveError("Bring a \(app.name) window forward and try again.")
    }

    // Suspend old-window observations before an intentional navigation. The
    // caller verifies the destination before adopting its focused window.
    func beginTransition() -> UUID {
        let id = UUID()
        transition = id
        observation?.cancel()
        observation = nil
        stopFrames()
        latest = nil
        return id
    }

    func focusedWindow(in original: DesktopWindow, transition id: UUID) throws -> DesktopWindow {
        try Task.checkCancellation()
        guard transition == id, target?.pid == original.pid,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid else {
            throw LiveError("The intended app lost focus.")
        }
        return DesktopWindow(app: original.app, pid: original.pid,
            ax: try axWindow(original.pid, browser: original.app.name))
    }

    func adopt(_ window: DesktopWindow, transition id: UUID) throws {
        try Task.checkCancellation()
        guard transition == id, target?.pid == window.pid,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
            CFEqual(try axWindow(window.pid, browser: window.app.name), window.ax) else {
            throw LiveError("The destination window changed.")
        }
        serial += 1
        target = window
        latest = nil
    }

    func endTransition(_ id: UUID) {
        guard transition == id else { return }
        transition = nil
        if (try? validate()) != nil { observe() }
    }

    func inspect(_ window: DesktopWindow) async throws -> DesktopSnapshot {
        let task = Task.detached(priority: .userInitiated) { try DesktopAX.scan(window) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func validate() throws -> DesktopWindow {
        try Task.checkCancellation()
        guard let target, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
            let actual = try? axWindow(target.pid, browser: target.app.name), CFEqual(actual, target.ax) else {
            throw LiveError("Return to the original app window.")
        }
        if let boundDocument, Self.documentIdentity(target) != boundDocument {
            throw LiveError("The selected document or browser tab changed. Return to the original document.")
        }
        return target
    }

    func snapshot() async throws -> DesktopSnapshot {
        let before = try validate()
        let id = serial
        let capture = Task.detached(priority: .userInitiated) { try DesktopAX.scan(before) }
        let next = try await withTaskCancellationHandler { try await capture.value } onCancel: { capture.cancel() }
        try Task.checkCancellation()
        let after = try validate()
        guard serial == id, CFEqual(before.ax, after.ax) else { throw LiveError("The app window changed.") }
        latest = next
        return next
    }

    func observedSnapshot() async throws -> DesktopSnapshot {
        let current = try validate()
        if let latest, latest.capturedAt.duration(to: .now) < .milliseconds(500), CFEqual(latest.target.ax, current.ax) { return latest }
        return try await snapshot()
    }

    func focus(_ node: DesktopNode, pressIfNeeded: Bool = true) throws -> AXUIElement {
        let window = try validate()
        var owner: pid_t = 0
        guard AXUIElementGetPid(node.ax, &owner) == .success, owner == window.pid,
            DesktopAX.element(node.ax, "AXWindow").map({ CFEqual($0, window.ax) }) ?? true else {
            throw LiveError("The editable field belongs to a different application or window.")
        }
        let app = AXUIElementCreateApplication(window.pid)
        if let focus = DesktopAX.element(app, "AXFocusedUIElement"), CFEqual(focus, node.ax) { return focus }
        AXUIElementSetAttributeValue(node.ax, "AXFocused" as CFString, kCFBooleanTrue)
        if pressIfNeeded, DesktopAX.element(app, "AXFocusedUIElement").map({ CFEqual($0, node.ax) }) != true {
            try DesktopAX.press(node.ax)
        }
        guard let focus = DesktopAX.element(app, "AXFocusedUIElement"), CFEqual(focus, node.ax) else {
            throw LiveError("I couldn’t verify the intended text field.")
        }
        return focus
    }

    func paste(_ text: String, in node: DesktopNode, replace old: String? = nil) async throws {
        guard !text.isEmpty, text.utf8.count <= 12000 else { throw LiveError("The text is too long to enter safely.") }
        while isPasting { try await Task.sleep(for: .milliseconds(25)) }
        isPasting = true
        defer { isPasting = false }
        let window = try validate()
        guard !AgentGuard.restrictedApp(window.app) else { throw LiveError("Text entry is unavailable in this application.") }
        let focused = try focus(node)
        let app = AXUIElementCreateApplication(window.pid)
        func stillFocused() -> Bool {
            DesktopAX.element(app, "AXFocusedUIElement").map { CFEqual($0, focused) } == true
        }
        if old != nil {
            _ = try validate()
            guard stillFocused() else { throw LiveError("The field lost focus.") }
            try DesktopAX.key(UInt16(kVK_ANSI_A), flags: .maskCommand, pid: window.pid)
            try await Task.sleep(for: .milliseconds(70))
            guard stillFocused() else { throw LiveError("The field lost focus.") }
            if let old, !old.isEmpty,
                let selected = axValue(focused, "AXSelectedText") as? String, selected != old {
                throw LiveError("I couldn’t select just the previous text.")
            }
        }
        try Task.checkCancellation()
        _ = try validate()
        guard stillFocused() else { throw LiveError("The field lost focus.") }
        let clipboard = NSPasteboard.general
        let original = (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        clipboard.clearContents()
        guard clipboard.setString(text, forType: .string) else { throw LiveError("Couldn’t prepare the text.") }
        let change = clipboard.changeCount
        defer {
            if clipboard.changeCount == change {
                clipboard.clearContents()
                if !original.isEmpty { clipboard.writeObjects(original) }
            }
        }
        onDispatch()
        _ = try validate()
        guard stillFocused() else { throw LiveError("The field lost focus.") }
        try DesktopAX.key(UInt16(kVK_ANSI_V), flags: .maskCommand, pid: window.pid)
        // Give the target process time to consume the paste before restoring the clipboard.
        await Task.detached { try? await Task.sleep(for: .milliseconds(280)) }.value
        try Task.checkCancellation()
    }

    private func observe() {
        observation?.cancel()
        guard transition == nil else { return }
        if capture == nil, stream == nil, CGPreflightScreenCaptureAccess() {
            capture = Task { [weak self] in
                guard let self else { return }
                try? await startFrames()
            }
        }
        observation = Task { [weak self] in
            var missed = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(260))
                    guard let self else { return }
                    if (try? validate()) == nil {
                        missed += 1
                        if missed < 3 { continue }
                        latest = nil
                        stopFrames()
                        onInvalidated()
                        return
                    }
                    missed = 0
                    _ = try? await snapshot()
                } catch { return }
            }
        }
    }

    func restartObservation() {
        if target != nil { observe() }
    }

    func newNote(_ text: String?) async throws {
        guard AXIsProcessTrusted() else { throw LiveError("Allow Accessibility for Paws in System Settings.") }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DesktopApp.textedit.bundle) else {
            throw LiveError("TextEdit is unavailable.")
        }
        clear()
        let application = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopApp.textedit.bundle).first
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let running: NSRunningApplication
        if let application { application.activate(); running = application }
        else { running = try await NSWorkspace.shared.openApplication(at: url, configuration: config) }
        let pid = running.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        for _ in 0..<25 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw LiveError("Bring TextEdit to the front.")
        }
        let former = axValue(app, "AXWindows") as? [AXUIElement] ?? []
        onDispatch()
        try DesktopAX.key(UInt16(kVK_ANSI_N), flags: .maskCommand, pid: pid)
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(120))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                throw LiveError("TextEdit lost focus.")
            }
            guard let window = try? axWindow(pid, browser: "TextEdit"),
                !former.contains(where: { CFEqual($0, window) }),
                axValue(window, "AXSubrole") as? String == "AXStandardWindow" else { continue }
            target = DesktopWindow(app: .textedit, pid: pid, ax: window)
            let state = try await snapshot()
            let editors = state.nodes.filter { $0.role == "AXTextArea" && $0.editable }
            guard editors.count == 1, let editor = editors.first, editor.value.isEmpty else { continue }
            if let text, !text.isEmpty {
                try await paste(text, in: editor)
                _ = try validate()
                guard axValue(editor.ax, "AXValue") as? String == text else { throw LiveError("I couldn't verify the TextEdit note.") }
            }
            observe()
            return
        }
        throw LiveError("I couldn't verify a new blank TextEdit document.")
    }

    /// Generic native document creation. The new window must be distinct from
    /// all previously open windows, and text is inserted only into a verified
    /// empty document editor. A template chooser becomes the next observation.
    func newDocument(text: String, in original: DesktopWindow, check: () throws -> Void) async throws -> String {
        guard text.utf8.count <= 12000 else { throw LiveError("The document text is too long for this action.") }
        _ = try validate()
        let former = axValue(AXUIElementCreateApplication(original.pid), "AXWindows") as? [AXUIElement] ?? [original.ax]
        let receipt = beginTransition()
        defer { endTransition(receipt) }
        try check()
        onDispatch()
        try DesktopAX.key(UInt16(kVK_ANSI_N), flags: .maskCommand, pid: original.pid)
        for _ in 0..<28 {
            try await Task.sleep(for: .milliseconds(120))
            try check()
            guard let next = try? focusedWindow(in: original, transition: receipt),
                !former.contains(where: { CFEqual($0, next.ax) }) else { continue }
            let state = try await inspect(next)
            try adopt(next, transition: receipt)
            try recordCreatedDocument(next)
            if text.isEmpty { return "Verified new native window opened; inspect the document or template chooser." }
            let editors = state.nodes.filter { $0.role == "AXTextArea" && $0.editable && $0.value.isEmpty }
            guard editors.count == 1, let editor = editors.first else { return "Verified new native window opened; complete template choice or focus a blank document before entering the text." }
            try check()
            try await paste(text, in: editor)
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(100))
                try check()
                let updated = try await snapshot()
                if updated.nodes.contains(where: { $0.role == "AXTextArea" && $0.value.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines) }) {
                    return "Verified new document contains the requested text: \(text.prefix(500))"
                }
            }
            throw LiveError("The new document did not confirm the requested text.")
        }
        throw LiveError("The app did not confirm a distinct new document window.")
    }

    func openDocument(_ path: String, in app: DesktopApp) async throws {
        let destination = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory),
            !isDirectory.boolValue, !["app", "pkg", "dmg", "sh", "command", "exe"].contains(destination.pathExtension.lowercased()),
            let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundle) else {
            throw LiveError("Choose an existing local document.")
        }
        let original = try validate()
        guard original.app == app else { throw LiveError("Return to the requested app.") }
        let receipt = beginTransition()
        defer { endTransition(receipt) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        onDispatch()
        _ = try await NSWorkspace.shared.open([destination], withApplicationAt: application, configuration: config)
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(150))
            guard let landed = try? focusedWindow(in: original, transition: receipt) else { continue }
            let document = (axValue(landed.ax, "AXDocument") as? String).flatMap(URL.init(string:))
            let title = axValue(landed.ax, "AXTitle") as? String ?? ""
            if document?.standardizedFileURL == destination || title.contains(destination.lastPathComponent) || title == destination.deletingPathExtension().lastPathComponent {
                try adopt(landed, transition: receipt)
                return
            }
        }
        throw LiveError("The requested document did not appear.")
    }

    private func publicPage(_ snapshot: DesktopSnapshot) -> URL? {
        guard let doc = snapshot.nodes.first(where: { $0.role == "AXWebArea" }), let url = DesktopAX.url(doc.ax),
            publicURL(url) else { return nil }
        return url
    }

    private func publicURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !["mail.google.com", "web.whatsapp.com"].contains(host) else { return false }
        return Navigation.allowed(url.absoluteString)
    }

    func interface(_ app: DesktopApp, request: String, choose: ([Candidate]) async throws -> Int?) async throws -> String? {
        let state = try await snapshot()
        guard state.target.app == app else { throw LiveError("Return to the selected app.") }
        if app == .safari, request.matches(#"(?i)^(?:search(?: for)?|open) "#) {
            let term = request.sub(#"(?i)^(?:search(?: for)?|open) "#)
            let destination = request.hasPrefix("open ") ? URL(string: term.contains("://") ? term : "https://" + term)
                : URL(string: Navigation.searchURL(term))
            if let destination, publicURL(destination) {
                _ = try validate()
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundle) else {
                    throw LiveError("Safari is unavailable.")
                }
                let receipt = beginTransition()
                defer { endTransition(receipt) }
                onDispatch()
                _ = try await NSWorkspace.shared.open([destination], withApplicationAt: safari, configuration: config)
                for _ in 0..<60 {
                    try await Task.sleep(for: .milliseconds(160))
                    guard let landed = try? focusedWindow(in: state.target, transition: receipt) else { continue }
                    let loaded = try await inspect(landed)
                    if let url = publicPage(loaded), Navigation.sameSite(url.host ?? "", destination.host ?? ""),
                        (destination.path.isEmpty || url.path == destination.path),
                        (destination.query == nil || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value?.cleaned == term.cleaned) {
                        try adopt(landed, transition: receipt)
                        return "Safari page opened"
                    }
                }
                throw LiveError("Safari didn’t confirm the requested page in the selected window.")
            }
        }
        if app == .safari, request == "go back" {
            guard let before = publicPage(state), let document = state.nodes.first(where: { $0.role == "AXWebArea" }) else {
                throw LiveError("Open a public page to go back in Safari.")
            }
            _ = try validate()
            onDispatch()
            if let back = state.nodes.first(where: { $0.role == "AXButton" && $0.enabled &&
                ($0.named("Back") || $0.subrole == "AXBackButton" || $0.named("Show the previous webpage")) }) {
                try DesktopAX.press(back.ax)
            } else {
                guard DesktopAX.url(document.ax) == before else { throw LiveError("The Safari tab changed.") }
                try DesktopAX.key(UInt16(kVK_ANSI_LeftBracket), flags: .maskCommand, pid: state.target.pid)
            }
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(140))
                if let after = publicPage(try await snapshot()), after != before { return "Safari went back" }
            }
            throw LiveError("Safari didn’t confirm Back.")
        }
        if app == .safari, request.matches(#"^(?:open|click|select) "#) {
            return try await followSafariLink(request, in: state, choose: choose)
        }
        if app == .safari, request.matches(#"^scroll (?:up|down)$"#) {
            return try await scrollSafari(request.hasSuffix("up") ? 1 : -1, in: state)
        }
        if app == .finder, request.matches(#"^open (?:my |the )?(?:downloads|documents|desktop|home)(?: folder)?$"#) {
            let requested = request.sub(#"^open (?:my |the )?"#).sub(#" folder$"#)
            return try await openFinderFolder(requested, in: state)
        }
        if app == .finder, request.matches(#"^(?:select|find|show) "#) {
            let name = request.sub(#"^(?:select|find|show) (?:the )?(?:file |folder )?"#)
            let matches = state.nodes.filter { $0.named(name) && ["AXRow", "AXCell", "AXImage"].contains($0.role) }
            if matches.count == 1, let node = matches.first {
                _ = try validate()
                if AXUIElementSetAttributeValue(node.ax, "AXSelected" as CFString, kCFBooleanTrue) == .success,
                    axValue(node.ax, "AXSelected") as? Bool == true { return "Finder item selected" }
                let bounds = DesktopAX.frame(state.target.ax)
                if bounds.intersects(DesktopAX.frame(node.ax)) {
                    onDispatch()
                    try DesktopAX.click(DesktopAX.frame(node.ax), in: bounds, pid: state.target.pid, expected: node.ax)
                    for _ in 0..<8 {
                        try await Task.sleep(for: .milliseconds(100))
                        let next = try await snapshot()
                        if next.nodes.contains(where: { $0.named(name) && $0.selected }) { return "Finder item selected" }
                    }
                }
            }
        }
        return nil
    }

    private func followSafariLink(_ request: String, in state: DesktopSnapshot,
        choose: ([Candidate]) async throws -> Int?) async throws -> String {
        guard let before = publicPage(state), let docIndex = state.nodes.firstIndex(where: { $0.role == "AXWebArea" }) else {
            throw LiveError("Open a public page in Safari first.")
        }
        let document = state.nodes[docIndex].ax
        let targetWindow = state.target
        let inspect = Task.detached(priority: .userInitiated) {
            try Page.inspect(targetWindow.pid, url: before.absoluteString, until: .now + .seconds(3), target: targetWindow)
        }
        let page = try await withTaskCancellationHandler { try await inspect.value } onCancel: { inspect.cancel() }
        let search = Navigation.isSearch(before.absoluteString)
        let candidates = (search ? Navigation.organic(page.items) : page.items).filter {
            guard $0.visible, let url = $0.destination.flatMap(URL.init(string:)) else { return false }
            return publicURL(url)
        }
        let target = request.sub(#"^(?:open|click|select) (?:the )?"#)
        let exact = candidates.indices.filter { candidates[$0].title.cleaned == target.cleaned }
        let found: Int?
        if let rank = Goal.rank(request), search {
            found = candidates.indices.contains(rank - 1) ? rank - 1 : nil
        } else if exact.count == 1 { found = exact.first }
        else if candidates.isEmpty { found = nil }
        else { found = try await choose(candidates) }
        guard let found, candidates.indices.contains(found), let expected = candidates[found].destination.flatMap(URL.init(string:)),
            publicURL(expected), let link = page.element(for: candidates[found]) else { throw LiveError("I couldn't verify the requested Safari link.") }
        let host = Navigation.wrappedResult(expected.absoluteString) ? candidates[found].sourceHost : expected.host
        guard let host, publicURL(URL(string: "https://" + host) ?? expected) else {
            throw LiveError("I couldn't verify the Safari link’s domain.")
        }
        let actual = try await snapshot()
        guard publicPage(actual) == before, let active = actual.nodes.first(where: { $0.role == "AXWebArea" }),
            CFEqual(active.ax, document), DesktopAX.url(link)?.absoluteString == candidates[found].url,
            DesktopAX.frame(state.target.ax).intersects(DesktopAX.frame(link)) else { throw LiveError("The link or Safari tab changed.") }
        _ = try validate()
        let transition = beginTransition()
        defer { endTransition(transition) }
        onDispatch()
        try DesktopAX.press(link)
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(150))
            guard let landing = try? focusedWindow(in: state.target, transition: transition),
                CFEqual(landing.ax, state.target.ax) else { continue }
            if let after = publicPage(try await self.inspect(landing)), after != before,
                Navigation.sameSite(after.host ?? "", host) {
                try adopt(landing, transition: transition)
                return "Browser navigation verified: \(after.absoluteString)"
            }
        }
        throw LiveError("Safari didn’t confirm the expected destination.")
    }

    private func scrollSafari(_ direction: Int, in state: DesktopSnapshot) async throws -> String {
        guard let address = publicPage(state), let doc = state.nodes.first(where: { $0.role == "AXWebArea" }) else {
            throw LiveError("Open a public page in Safari first.")
        }
        let frame = DesktopAX.frame(doc.ax).intersection(DesktopAX.frame(state.target.ax))
        let anchors = state.nodes.filter { ["AXLink", "AXHeading", "AXStaticText"].contains($0.role) }.prefix(160)
            .compactMap { node -> (AXUIElement, CGFloat)? in
                let rect = DesktopAX.frame(node.ax)
                return !rect.isEmpty && frame.intersects(rect) ? (node.ax, rect.midY) : nil
            }
        guard !anchors.isEmpty, !frame.isEmpty,
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: Int32(direction * 440), wheel2: 0, wheel3: 0) else { throw LiveError("I couldn't measure Safari’s page position.") }
        _ = try validate()
        guard DesktopAX.url(doc.ax) == address else { throw LiveError("The Safari tab changed.") }
        event.location = CGPoint(x: frame.midX, y: frame.midY)
        DesktopAX.markSynthetic(event)
        onDispatch()
        event.postToPid(state.target.pid)
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(120))
            _ = try validate()
            guard DesktopAX.url(doc.ax) == address else { throw LiveError("The Safari tab changed.") }
            if anchors.contains(where: { node, y in
                let rect = DesktopAX.frame(node)
                return !rect.isEmpty && (rect.midY - y) * CGFloat(direction) > 10
            }) { return direction > 0 ? "Safari scrolled up" : "Safari scrolled down" }
        }
        throw LiveError("The page didn’t move. It may be at the edge.")
    }

    private func openFinderFolder(_ name: String, in state: DesktopSnapshot) async throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let destination = name == "home" ? home : home.appending(path: name.capitalized, directoryHint: .isDirectory)
        let window = try validate()
        let receipt = beginTransition()
        defer { endTransition(receipt) }
        onDispatch()
        guard NSWorkspace.shared.open(destination) else { throw LiveError("Finder couldn't open that folder.") }
        for _ in 0..<48 {
            try await Task.sleep(for: .milliseconds(120))
            guard let next = try? focusedWindow(in: window, transition: receipt) else { continue }
            let landed = next.ax
            if
                (DesktopAX.url(landed)?.standardizedFileURL == destination.standardizedFileURL ||
                    (axValue(landed, "AXTitle") as? String)?.cleaned == destination.lastPathComponent.cleaned) {
                try adopt(next, transition: receipt)
                return "Finder folder opened"
            }
        }
        throw LiveError("Finder didn't confirm the requested folder.")
    }

    func researchText(_ snapshot: DesktopSnapshot, question: String) async throws -> String {
        guard let url = publicPage(snapshot) else { return try visibleText(snapshot) }
        let window = snapshot.target
        let task = Task.detached(priority: .userInitiated) {
            try Page.inspect(window.pid, url: url.absoluteString, until: .now + .seconds(3), target: window)
        }
        let page = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard publicPage(try await self.snapshot()) == url else { throw LiveError("The research page changed.") }
        let omitted: Set<String> = ["what", "from", "this", "page", "tell", "summarize", "summarise", "visible", "about", "read"]
        let terms = Set(question.cleaned.split(separator: " ").map(String.init).filter { $0.count > 3 && !omitted.contains($0) })
        let ranked = page.items.indices.sorted { a, b in
            func score(_ index: Int) -> Int {
                let title = page.items[index].title.cleaned
                return terms.filter { title.contains($0) }.count * 5 + (page.items[index].visible ? 1 : 0)
            }
            return score(a) == score(b) ? a < b : score(a) > score(b)
        }
        var used = Set<Int>()
        var labels: [String] = []
        for index in ranked.prefix(24) {
            for nearby in max(0, index - 2)...min(page.items.count - 1, index + 2) where used.insert(nearby).inserted {
                labels.append(page.items[nearby].title)
            }
        }
        return "Source: " + url.absoluteString + "\n" + String(labels.joined(separator: "\n").prefix(4200))
    }

    func visibleText(_ snapshot: DesktopSnapshot) throws -> String {
        _ = try validate()
        let viewport = DesktopAX.frame(snapshot.target.ax)
        let roles = ["AXStaticText", "AXHeading", "AXTextArea", "AXTextField", "AXRow", "AXCell", "AXImage", "AXLink", "AXButton", "AXDescriptionList"]
        let content = snapshot.nodes.filter { roles.contains($0.role) && !$0.label.isEmpty }.prefix(350)
        var labels: [String] = []
        for node in content {
            let frame = DesktopAX.frame(node.ax)
            guard !frame.isEmpty, viewport.intersects(frame) else { continue }
            let name = [node.title, node.description].first { !$0.isEmpty } ?? ""
            let label = node.value.isEmpty || node.value == name ? name : (name.isEmpty ? node.value : name + ": " + node.value)
            if !label.isEmpty && !labels.contains(label) { labels.append(String(label.prefix(600))) }
        }
        return labels.joined(separator: "\n")
    }

    func windowImage(maxAge: Duration = .seconds(2)) async throws -> Data? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let before = try validate()
        if let frames {
            let jpeg = await Task.detached { frames.jpeg(maxAge: maxAge) }.value
            _ = try validate()
            if let jpeg { return jpeg }
        }
        guard let window = try await captureWindow(before) else { return nil }
        let frame = window.frame
        let config = SCStreamConfiguration()
        config.width = min(1280, max(1, Int(frame.width)))
        config.height = max(1, Int(frame.height * CGFloat(config.width) / frame.width))
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
        _ = try validate()
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }

    private func captureWindow(_ before: DesktopWindow) async throws -> SCWindow? {
        let sources = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let current = try validate()
        guard CFEqual(before.ax, current.ax) else { return nil }
        let frame = DesktopAX.frame(current.ax)
        let candidates = sources.windows.filter {
            $0.owningApplication?.processID == before.pid && $0.isOnScreen && frame.insetBy(dx: -4, dy: -4).contains($0.frame)
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private func startFrames() async throws {
        let target = try validate()
        guard let window = try await captureWindow(target), window.frame.width > 0 else { return }
        let configuration = SCStreamConfiguration()
        configuration.width = min(1152, Int(window.frame.width))
        configuration.height = max(2, Int(window.frame.height * CGFloat(configuration.width) / window.frame.width))
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 4)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: nil)
        let frames = Frames()
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: DispatchQueue(label: "paws.desktop.frames"))
        try await stream.startCapture()
        guard let before = try? validate(), CFEqual(before.ax, target.ax) else {
            try? await stream.stopCapture()
            return
        }
        self.stream = stream
        self.frames = frames
    }

    private func stopFrames() {
        capture?.cancel()
        capture = nil
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
        frames = nil
    }

    func clear() {
        transition = nil
        serial += 1
        observation?.cancel()
        observation = nil
        stopFrames()
        latest = nil
        target = nil
    }
}
