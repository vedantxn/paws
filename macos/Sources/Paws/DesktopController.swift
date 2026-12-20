import AppKit
import ApplicationServices
import Carbon
import Vision
import ImageIO

struct ScreenText: Sendable {
    let text: String
    let bounds: CGRect
}

enum DesktopVision {
    static func sameRegion(_ original: Data, _ current: Data, point: String) async -> Bool {
        let coordinates = point.split(separator: ",").compactMap { Double($0) }
        guard coordinates.count == 2, coordinates.allSatisfy({ (0...1000).contains($0) }) else { return false }
        return await Task.detached(priority: .userInitiated) {
            func patch(_ data: Data) -> [UInt8]? {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                    let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                let centerX = coordinates[0] / 1000 * Double(image.width)
                let centerY = coordinates[1] / 1000 * Double(image.height)
                let radiusX = max(12, Double(image.width) * 0.025)
                let radiusY = max(12, Double(image.height) * 0.025)
                let rect = CGRect(x: centerX-radiusX, y: centerY-radiusY, width: radiusX*2, height: radiusY*2)
                    .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                guard let cropped = image.cropping(to: rect.integral) else { return nil }
                var pixels = [UInt8](repeating: 0, count: 32*32)
                let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
                    guard let context = CGContext(data: buffer.baseAddress, width: 32, height: 32,
                        bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 32, height: 32))
                    return true
                }
                return rendered ? pixels : nil
            }
            guard let a = patch(original), let b = patch(current) else { return false }
            let differences = zip(a, b).map { abs(Int($0.0)-Int($0.1)) }
            let average = Double(differences.reduce(0, +)) / Double(differences.count)
            let changed = differences.filter { $0 > 35 }.count
            return average < 18 && changed < differences.count / 5
        }.value
    }

    static func read(_ jpeg: Data) async -> [ScreenText] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            let handler = VNImageRequestHandler(data: jpeg)
            guard (try? handler.perform([request])) != nil else { return [] }
            return (request.results ?? []).compactMap {
                guard let text = $0.topCandidates(1).first?.string, !text.isEmpty else { return nil }
                return ScreenText(text: text, bounds: $0.boundingBox)
            }
        }.value
    }
}

@MainActor final class DesktopController {
    let surface: DesktopSurface
    init(_ surface: DesktopSurface) { self.surface = surface }

    private enum Operation {
        case press(DesktopNode)
        case select(DesktopNode)
        case field(DesktopNode)
        case point(ScreenText)
        case scroll(Int)
        case finish
    }
    private struct Option {
        let label: String
        let operation: Operation
    }

    private func safeLabel(_ label: String) -> Bool {
        !label.isEmpty && label.count < 180 &&
            !label.cleaned.matches(#"\b(?:send|submit|purchase|buy|pay|delete|erase|remove|trash|publish|share|transfer|confirm|checkout|allow|approve|password|sign in|log in|sign out|install)\b"#)
    }

    func execute(_ goal: String, brain: Brain, check: () throws -> Void) async throws -> String {
        try check()
        let initial = try await surface.snapshot()
        let app = initial.target.app
        // Messaging and web navigation retain their narrowly verified adapters.
        guard app != .whatsapp, app != .safari, app.bundle != "com.google.Chrome",
            app.bundle != "com.apple.mail", app.bundle != "com.apple.MobileSMS" else {
            throw LiveError("Use the app's verified navigation or draft controls.")
        }
        if let expression = KeypadExpression(goal), try await enterExpression(expression, in: initial, check: check) {
            return "\(app.name) calculation verified"
        }
        var history: [String] = []
        var failures = 0
        for _ in 0..<10 {
            try check()
            let state = try await surface.snapshot()
            let viewport = DesktopAX.frame(state.target.ax)
            let content = try surface.visibleText(state)
            var options: [Option] = []
            for node in state.nodes where node.enabled && !node.secure && safeLabel(node.label) {
                let rect = DesktopAX.frame(node.ax)
                guard !rect.isEmpty, viewport.intersects(rect) else { continue }
                if node.editable {
                    options.append(Option(label: "Enter text in " + node.label, operation: .field(node)))
                } else if ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXDisclosureTriangle", "AXTab", "AXLink"].contains(node.role) {
                    options.append(Option(label: "Press " + node.label, operation: .press(node)))
                } else if ["AXRow", "AXCell", "AXImage"].contains(node.role) {
                    options.append(Option(label: "Select " + node.label, operation: .select(node)))
                }
            }
            let terms = Set(goal.cleaned.split(separator: " ").filter { $0.count > 2 }.map(String.init))
            options = options.enumerated().sorted { left, right in
                let l = terms.filter { left.element.label.cleaned.contains($0) }.count
                let r = terms.filter { right.element.label.cleaned.contains($0) }.count
                return l == r ? left.offset < right.offset : l > r
            }.prefix(48).map(\.element)
            let image = options.isEmpty || failures > 0 ? try? await surface.windowImage() : nil
            if let image {
                let text = await DesktopVision.read(image)
                for item in text.prefix(40) where safeLabel(item.text) {
                    options.append(Option(label: "Click visible text " + item.text, operation: .point(item)))
                }
            }
            options.append(Option(label: "Scroll down", operation: .scroll(-1)))
            options.append(Option(label: "Scroll up", operation: .scroll(1)))
            if history.contains(where: { $0.hasPrefix("Verified:") }) && history.last?.hasPrefix("Outcome not verified") != true { options.append(Option(label: "Finish because the requested outcome is visible", operation: .finish)) }
            let selected = try await brain.chooseDesktop(goal: goal, content: content, history: history,
                options: options.map(\.label), image: image)
            try check()
            guard let selected, options.indices.contains(selected) else { throw LiveError("I couldn't identify the next control in \(app.name).") }
            let option = options[selected]
            if case .finish = option.operation {
                guard history.contains(where: { $0.hasPrefix("Verified:") }) else {
                    throw LiveError("No action outcome was verified.")
                }
                let success = try await brain.verifyDesktop(goal: goal, content: content, history: history, image: image)
                try check()
                if success { return "\(app.name) task completed" }
                failures += 1
                history.append("Outcome not verified; identify the missing step.")
                if failures >= 3 { throw LiveError("The requested outcome is still unverified.") }
                continue
            }
            let fieldText: String?
            if case .field(let node) = option.operation {
                fieldText = try await brain.desktopText(goal: goal, field: node.label, content: content)
            } else { fieldText = nil }
            try check()
            let current = try await surface.snapshot()
            guard CFEqual(current.target.ax, state.target.ax),
                fingerprint(current) == fingerprint(state) else {
                failures += 1
                if failures >= 3 { throw LiveError("The controls keep changing.") }
                continue
            }
            try check()
            let receipt = surface.beginTransition()
            do {
                surface.onDispatch()
                switch option.operation {
                case .press(let node):
                    if (try? DesktopAX.press(node.ax)) == nil {
                        try DesktopAX.click(DesktopAX.frame(node.ax), in: viewport, pid: state.target.pid, expected: node.ax)
                    }
                case .select(let node):
                    if AXUIElementSetAttributeValue(node.ax, "AXSelected" as CFString, kCFBooleanTrue) != .success {
                        try DesktopAX.click(DesktopAX.frame(node.ax), in: viewport, pid: state.target.pid, expected: node.ax)
                    }
                case .field(let node):
                    guard let fieldText else { throw LiveError("No text was prepared.") }
                    try check()
                    try await surface.paste(fieldText, in: node, replace: node.value.isEmpty ? nil : node.value)
                case .point(let text):
                    guard let image, let fresh = try await surface.windowImage() else { throw LiveError("The screen changed.") }
                    let newText = await DesktopVision.read(fresh).filter { $0.text == text.text }
                    guard newText.count == 1, let target = newText.first,
                        abs(target.bounds.midX - text.bounds.midX) < 0.02,
                        abs(target.bounds.midY - text.bounds.midY) < 0.02, !image.isEmpty else {
                        throw LiveError("The visual target moved.")
                    }
                    try check()
                    let rect = CGRect(x: viewport.minX + target.bounds.minX * viewport.width,
                        y: viewport.minY + (1 - target.bounds.maxY) * viewport.height,
                        width: target.bounds.width * viewport.width, height: target.bounds.height * viewport.height)
                    try DesktopAX.click(rect, in: viewport, pid: state.target.pid)
                case .scroll(let direction):
                    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                        wheel1: Int32(direction * 400), wheel2: 0, wheel3: 0) else { throw LiveError("Scroll unavailable.") }
                    event.location = CGPoint(x: viewport.midX, y: viewport.midY)
                    DesktopAX.markSynthetic(event)
                    event.postToPid(state.target.pid)
                case .finish: break
                }
                var verified = false
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(150))
                    try check()
                    guard let landed = try? surface.focusedWindow(in: state.target, transition: receipt) else { continue }
                    let next = try await surface.inspect(landed)
                    if !CFEqual(landed.ax, state.target.ax) || fingerprint(next) != fingerprint(state) {
                        try surface.adopt(landed, transition: receipt)
                        verified = true
                        break
                    }
                }
                surface.endTransition(receipt)
                history.append((verified ? "Verified: " : "No visible change: ") + option.label)
                failures = verified ? 0 : failures + 1
            } catch {
                surface.endTransition(receipt)
                try check()
                history.append("Failed: " + option.label)
                failures += 1
            }
            if failures >= 3 { throw LiveError("Three attempts in \(app.name) could not be verified.") }
        }
        throw LiveError("The task needs more guidance.")
    }

    private func fingerprint(_ state: DesktopSnapshot) -> String {
        state.nodes.prefix(250).map { $0.role + ":" + $0.label + ":" + $0.value + ":" + String($0.selected) }.joined(separator: "\n")
    }

    func enterExpression(_ expression: KeypadExpression, in state: DesktopSnapshot,
        check: () throws -> Void) async throws -> Bool {
        let buttons = state.nodes.filter { $0.role == "AXButton" }.map(\.label)
        guard AgentGuard.keypadSequence("1", labels: buttons) else { return false }
        let clear = state.nodes.first { $0.role == "AXButton" && ["ac", "c", "clear", "all clear"].contains($0.label.cleaned) }
        let aliases: [Character: [String]] = ["0": ["0", "zero"], "1": ["1", "one"], "2": ["2", "two"], "3": ["3", "three"], "4": ["4", "four"], "5": ["5", "five"], "6": ["6", "six"], "7": ["7", "seven"], "8": ["8", "eight"], "9": ["9", "nine"], "+": ["+", "add", "plus"], "-": ["-", "subtract", "minus"], "*": ["*", "×", "multiply", "times"], "/": ["/", "÷", "divide"], "=": ["=", "equals"]]
        let controls = expression.symbols.compactMap { symbol -> DesktopNode? in
            let matches = state.nodes.filter { node in node.role == "AXButton" && aliases[symbol, default: []].contains(node.label.cleaned) }
            return matches.count == 1 ? matches.first : nil
        }
        try check()
        surface.onDispatch()
        if let clear {
            try DesktopAX.press(clear.ax)
            // Some keypads expose Clear for the current operand and All Clear
            // after it is cleared. Resolve the latter only when it appears.
            if let reset = try await surface.snapshot().nodes.first(where: { $0.role == "AXButton" && ["ac", "all clear"].contains($0.label.cleaned) }) {
                try check()
                try DesktopAX.press(reset.ax)
            }
        }
        if controls.count == expression.symbols.count {
            for control in controls {
                try check()
                _ = try surface.validate()
                try DesktopAX.press(control.ax)
            }
        } else {
            for code in expression.keys {
                try check()
                _ = try surface.validate()
                try DesktopAX.key(code, pid: state.target.pid)
                try await Task.sleep(for: .milliseconds(35))
            }
        }
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(120))
            try check()
            let updated = try await surface.snapshot()
            if updated.nodes.contains(where: {
                guard $0.role != "AXButton" else { return false }
                return [$0.label, $0.value].contains { text in
                    let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
                    let numeric = clean.lowercased().sub(#"^(?:result|display)[\s,:]+"#).sub(#"[\s,:]+(?:result|display)$"#)
                        .replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return numeric == expression.result
                }
            }) { return true }
        }
        throw LiveError("I couldn't verify the calculated result.")
    }
}

// A deterministic keyboard path for simple numeric expressions on any visible
// keypad. Verification uses the real display, independent of model output.
struct KeypadExpression {
    let keys: [CGKeyCode]
    let symbols: [Character]
    let result: String
    init?(_ goal: String) {
        let words = goal.cleaned.sub(#"^(?:calculate|compute|what is) "#)
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-")
        let pattern = #"^(-?\d+)\s*(times|multiplied by|plus|minus|divided by|[+*/-])\s*(-?\d+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
            let left = Range(match.range(at: 1), in: words), let op = Range(match.range(at: 2), in: words),
            let right = Range(match.range(at: 3), in: words), let a = Int(words[left]), let b = Int(words[right]),
            a >= 0, b >= 0, a <= 1_000_000, b <= 1_000_000 else { return nil }
        let operation: CGKeyCode
        let value: Int
        let symbol: Character
        switch words[op] {
        case "times", "multiplied by", "*": operation = UInt16(kVK_ANSI_KeypadMultiply); value = a * b; symbol = "*"
        case "plus", "+": operation = UInt16(kVK_ANSI_KeypadPlus); value = a + b; symbol = "+"
        case "minus", "-": operation = UInt16(kVK_ANSI_KeypadMinus); value = a - b; symbol = "-"
        default:
            guard b != 0, a % b == 0 else { return nil }
            operation = UInt16(kVK_ANSI_KeypadDivide); value = a / b; symbol = "/"
        }
        let digits: [CGKeyCode] = [UInt16(kVK_ANSI_Keypad0), UInt16(kVK_ANSI_Keypad1), UInt16(kVK_ANSI_Keypad2),
            UInt16(kVK_ANSI_Keypad3), UInt16(kVK_ANSI_Keypad4), UInt16(kVK_ANSI_Keypad5), UInt16(kVK_ANSI_Keypad6),
            UInt16(kVK_ANSI_Keypad7), UInt16(kVK_ANSI_Keypad8), UInt16(kVK_ANSI_Keypad9)]
        func codes(_ number: Int) -> [CGKeyCode] { String(number).compactMap { $0.wholeNumberValue.map { digits[$0] } } }
        keys = codes(a) + [operation] + codes(b) + [UInt16(kVK_ANSI_KeypadEquals)]
        symbols = Array(String(a)) + [symbol] + Array(String(b)) + ["="]
        result = String(value)
    }
}
