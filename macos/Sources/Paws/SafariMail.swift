import AppKit
import ApplicationServices
import Carbon

struct GmailAddress: Equatable {
    let url: URL
    init?(_ url: URL) {
        guard url.scheme == "https", url.host == "mail.google.com",
            url.user == nil, url.password == nil, url.port == nil, url.path.hasPrefix("/mail/") else { return nil }
        self.url = url
    }
    var route: [Substring] { (url.fragment ?? "").split(separator: "/") }
    var thread: Substring? {
        guard route.count > 1, let last = route.last,
            last.count > 12, last.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return last
    }
}

struct GmailReplyText {
    let authored: String
    let quote: String
    init(_ value: String) {
        if let match = value.range(of: #"(?m)^On [^\n]{1,350} wrote:[^\S\n]*$"#, options: .regularExpression) {
            authored = String(value[..<match.lowerBound])
            quote = String(value[match.lowerBound...])
        } else {
            authored = value
            quote = ""
        }
    }
}

private struct MailElement {
    let ax: AXUIElement
    let role: String
    let label: String
    var value: String { axValue(ax, "AXValue") as? String ?? "" }
    var url: URL? { axValue(ax, "AXURL") as? URL }
    init(_ ax: AXUIElement) {
        self.ax = ax
        role = axValue(ax, "AXRole") as? String ?? ""
        label = ["AXTitle", "AXDescription", "AXHelp"].compactMap { axValue(ax, $0) as? String }
            .first { !$0.isEmpty } ?? ""
    }
}

@MainActor final class SafariMail {
    static let bundle = "com.apple.Safari"
    private var pid: pid_t = 0
    private var window: AXUIElement?
    private var web: AXUIElement?
    private var draft: (thread: GmailAddress, editor: AXUIElement, body: String, quote: String)?
    private var pending: (preview: DeliveryReview, thread: GmailAddress, editor: AXUIElement, button: AXUIElement)?
    var opened: Bool { web != nil }

    private func descendants(_ root: AXUIElement, limit: Int = 2800, skipWeb: Bool = false) -> [MailElement] {
        var output = [MailElement]()
        var stack = [root]
        let end = ContinuousClock.now + .seconds(3)
        while let next = stack.popLast(), output.count < limit, ContinuousClock.now < end, !Task.isCancelled {
            let element = MailElement(next)
            output.append(element)
            if element.role == "AXStaticText" || (skipWeb && element.role == "AXWebArea" && !CFEqual(next, root)) { continue }
            stack.append(contentsOf: (axValue(next, "AXChildren") as? [AXUIElement] ?? []).reversed())
        }
        return output
    }

    private func focusedDocument() throws -> (AXUIElement, MailElement) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw LiveError("Return to the Gmail tab in Safari.")
        }
        let win = try axWindow(pid, browser: "Safari")
        guard let document = descendants(win, limit: 120, skipWeb: true).first(where: { $0.role == "AXWebArea" }) else {
            throw LiveError("Safari hasn't loaded the Gmail tab.")
        }
        return (win, document)
    }

    func open() async throws {
        if opened {
            NSRunningApplication(processIdentifier: pid)?.activate()
            for _ in 0..<12 {
                try Task.checkCancellation()
                if (try? current()) != nil { return }
                try await Task.sleep(for: .milliseconds(150))
            }
            // An explicit check can rebind the active Gmail tab. A draft edit
            // always uses its previously verified thread and editor.
            window = nil
            web = nil
        }
        guard AXIsProcessTrusted() else { throw LiveError("Allow Accessibility for Paws to use Safari.") }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundle) else {
            throw LiveError("Safari is unavailable.")
        }
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).first
        if let app {
            pid = app.processIdentifier
            app.activate()
            try await Task.sleep(for: .milliseconds(300))
            if let (win, doc) = try? focusedDocument(), let url = doc.url, GmailAddress(url) != nil {
                window = win
                web = doc.ax
                return
            }
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let launched = try await NSWorkspace.shared.open([URL(string: "https://mail.google.com/mail/")!],
            withApplicationAt: appURL, configuration: config)
        pid = launched.processIdentifier
        for _ in 0..<45 {
            try await Task.sleep(for: .milliseconds(200))
            if let (win, doc) = try? focusedDocument(), let url = doc.url, GmailAddress(url) != nil {
                window = win
                web = doc.ax
                return
            }
        }
        throw LiveError("Open your signed-in Gmail tab in Safari and try again.")
    }

    func waitForContent() async throws {
        for _ in 0..<35 {
            try Task.checkCancellation()
            if let (active, document) = try? focusedDocument(), let url = document.url,
                let address = GmailAddress(url) {
                window = active
                web = document.ax
                if address.thread == nil, let inbox = try? inbox(), inbox.count > 0 { return }
                if address.thread != nil, (try? readThread()) != nil { return }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw LiveError("Gmail did not finish loading its mail content.")
    }

    func current() throws -> GmailAddress {
        guard let window, let web else { throw LiveError("Open Gmail in Safari first.") }
        let (activeWindow, doc) = try focusedDocument()
        guard CFEqual(window, activeWindow), CFEqual(web, doc.ax),
              let url = doc.url, let address = GmailAddress(url) else {
            throw LiveError("Return to the original Gmail tab in Safari.")
        }
        return address
    }

    func isUserInteraction(_ event: NSEvent) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && opened
    }

    private func mainContent(includeMessage: Bool = false) throws -> [MailElement] {
        _ = try current()
        guard let web else { throw LiveError("Open Gmail first.") }
        let page = descendants(web, skipWeb: true)
        guard let main = page.first(where: {
            axValue($0.ax, "AXSubrole") as? String == "AXLandmarkMain" || $0.role == "AXLandmarkMain"
        }) else {
            throw LiveError("Gmail’s mail content isn't available yet.")
        }
        return descendants(main.ax, skipWeb: !includeMessage)
    }

    private func editor(in content: [MailElement]) -> MailElement? {
        content.first { ["AXTextArea", "AXTextField"].contains($0.role)
            && $0.label.cleaned == "message body" }
    }
    private func reply(in content: [MailElement]) -> MailElement? {
        content.last { $0.role == "AXButton" && $0.label.cleaned == "reply" }
    }

    func inbox() throws -> (count: Int, subjects: [String]) {
        let content = try mainContent()
        let rows = content.filter { $0.role == "AXRow" }
        return (rows.count, rows.prefix(50).compactMap { subjectLink(in: $0)?.subject })
    }

    private func subjectLink(in row: MailElement) -> (link: MailElement, subject: String)? {
        let links = descendants(row.ax, limit: 55, skipWeb: true).filter { $0.role == "AXLink" && !$0.label.isEmpty }
        guard let link = links.first(where: { $0.url.flatMap(GmailAddress.init)?.thread != nil })
            ?? (links.count == 1 ? links.first : nil) else { return nil }
        // Safari exposes Gmail's subject and snippet in one clickable link
        // without AXURL. The first static-text child is the subject.
        let subject = descendants(link.ax, limit: 12).first {
            $0.role == "AXStaticText" && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }?.value ?? link.label
        return subject.isEmpty ? nil : (link, subject)
    }

    func readThread() throws -> (GmailAddress, String) {
        let address = try current()
        let content = try mainContent()
        guard address.thread != nil, reply(in: content) != nil || editor(in: content) != nil else {
            throw LiveError("Open a Gmail conversation, then ask me to draft a reply.")
        }
        let body = try mainContent(includeMessage: true).filter { $0.role == "AXStaticText" || $0.role == "AXHeading" }.compactMap {
            [$0.value, $0.label].first { !$0.isEmpty }
        }.joined(separator: "\n")
        guard body.count >= 12 else { throw LiveError("I couldn’t read this Gmail conversation.") }
        return (address, String(body.prefix(6000)))
    }

    func openThread(matching subject: String) async throws {
        let original = try current()
        let content = try mainContent()
        guard editor(in: content) == nil else { throw LiveError("Close the current Gmail reply before opening another thread.") }
        let matching = content.filter { $0.role == "AXRow" }.compactMap { subjectLink(in: $0) }
            .filter { $0.subject.cleaned.contains(subject.cleaned) }
        guard !subject.cleaned.isEmpty, matching.count == 1, let target = matching.first else {
            throw LiveError("Say a unique subject from the visible inbox, or open the conversation in Safari.")
        }
        let intended = target.link.url.flatMap(GmailAddress.init)
        guard try current() == original else { throw LiveError("The Gmail page changed.") }
        try press(target.link.ax)
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(200))
            guard let (win, doc) = try? focusedDocument(), let url = doc.url, let address = GmailAddress(url),
                address.url.path == original.url.path, address != original, address.thread != nil else { continue }
            if let expected = intended?.thread, address.thread != expected { throw LiveError("Gmail opened a different thread.") }
            let labels = descendants(doc.ax, limit: 1800, skipWeb: true).filter {
                $0.role == "AXHeading" || $0.role == "AXStaticText"
            }.map { ($0.label + " " + $0.value).cleaned }
            guard labels.contains(where: { $0.contains(target.subject.cleaned) }) else { continue }
            window = win
            web = doc.ax
            return
        }
        throw LiveError("Gmail didn’t confirm that conversation.")
    }

    func insert(_ body: String, into thread: GmailAddress) async throws {
        guard try current() == thread else { throw LiveError("The conversation changed.") }
        let content = try mainContent()
        let field: MailElement
        if let draft {
            guard draft.thread == thread, let live = editor(in: content),
                CFEqual(draft.editor, live.ax), matchesDraft(live.value, body: draft.body, quote: draft.quote) else {
                throw LiveError("The draft changed in Gmail. I left it untouched.")
            }
            field = live
        } else if let live = editor(in: content) {
            guard normalized(GmailReplyText(live.value).authored).isEmpty else {
                throw LiveError("A reply already has text. I left the existing draft untouched.")
            }
            field = live
        } else {
            guard let button = reply(in: content) else {
                throw LiveError("Open a replyable message without an existing draft.")
            }
            try Task.checkCancellation()
            guard try current() == thread else { throw LiveError("The conversation changed.") }
            try press(button.ax)
            var replyField: MailElement?
            for _ in 0..<15 {
                try await Task.sleep(for: .milliseconds(140))
                guard try current() == thread else { throw LiveError("The conversation changed.") }
                if let live = editor(in: try mainContent()) { replyField = live; break }
            }
            guard let replyField, normalized(GmailReplyText(replyField.value).authored).isEmpty else {
                throw LiveError("I couldn’t verify an empty Gmail reply body.")
            }
            field = replyField
        }
        try Task.checkCancellation()
        guard try current() == thread else { throw LiveError("The conversation changed.") }
        let before = GmailReplyText(field.value)
        try await replace(field: field, reply: before, body: body, thread: thread)
        guard try current() == thread, let updated = editor(in: try mainContent()),
            CFEqual(updated.ax, field.ax), matchesDraft(updated.value, body: body, quote: before.quote) else {
            throw LiveError("I couldn’t verify the new draft text in Safari.")
        }
        draft = (thread, field.ax, body, before.quote)
    }

    func verifyDraft() throws -> String {
        guard let draft, try current() == draft.thread,
            let field = editor(in: try mainContent()), CFEqual(draft.editor, field.ax),
            matchesDraft(field.value, body: draft.body, quote: draft.quote) else {
            throw LiveError("No verified Paws draft in this tab.")
        }
        return GmailReplyText(field.value).authored.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func delivery() throws -> (thread: GmailAddress, editor: AXUIElement, button: AXUIElement, account: String, recipient: String, body: String) {
        let thread = try current()
        guard let draft, let web, draft.thread == thread else { throw LiveError("Open a verified Paws reply first.") }
        _ = try verifyDraft()
        let body = axValue(draft.editor, "AXValue") as? String ?? ""
        let titles = [web, window].compactMap { $0 }.flatMap { element in
            ["AXTitle", "AXDescription"].compactMap { axValue(element, $0) as? String }
        }
        let accounts = titles.compactMap { title -> String? in
            guard title.hasSuffix(" - Gmail") else { return nil }
            return title.components(separatedBy: " - ").dropLast().last
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let account = Self.addresses(in: accounts.joined(separator: " ")).only else {
            throw LiveError("I couldn't verify the active Gmail account.")
        }
        var parent = DesktopAX.element(draft.editor, "AXParent")
        for _ in 0..<7 {
            guard let container = parent, !CFEqual(container, web) else { break }
            let nodes = descendants(container, limit: 100, skipWeb: true)
            let buttons = nodes.filter { $0.role == "AXButton" && WhatsAppCopy.clean($0.label).matches(#"(?i)^send(?:\s*\(|$)"#) }
            if buttons.count == 1, let button = buttons.first,
                let editorIndex = nodes.firstIndex(where: { CFEqual($0.ax, draft.editor) }) {
                let data = nodes[..<editorIndex].filter { ["AXStaticText", "AXButton", "AXTextField"].contains($0.role) }
                let recipients = Self.addresses(in: data.map { $0.label + " " + $0.value }.joined(separator: " "))
                guard let recipient = recipients.only else { throw LiveError("I couldn't verify exactly one Gmail recipient.") }
                guard try current() == thread else { throw LiveError("The Gmail thread changed.") }
                return (thread, draft.editor, button.ax, account, recipient, body)
            }
            parent = DesktopAX.element(container, "AXParent")
        }
        throw LiveError("I couldn't verify the Send button for this Gmail reply.")
    }

    private static func addresses(in value: String) -> Set<String> {
        let pattern = #"[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return Set(regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap {
            Range($0.range, in: value).map { String(value[$0]) }
        })
    }

    func review() throws -> DeliveryReview {
        let current = try delivery()
        let preview = DeliveryReview(app: "Gmail", account: current.account, recipient: current.recipient, text: current.body)
        pending = (preview, current.thread, current.editor, current.button)
        return preview
    }

    func revokeReview() { pending = nil }

    func approve(_ id: UUID, stillApproved: @MainActor () throws -> Void) async throws -> Bool {
        guard let request = pending, request.preview.id == id, !request.preview.expired else {
            throw LiveError("The Gmail review expired. Request a new review.")
        }
        pending = nil
        let now = try delivery()
        guard now.thread == request.thread, CFEqual(now.editor, request.editor), CFEqual(now.button, request.button),
            now.account == request.preview.account, now.recipient == request.preview.recipient,
            now.body == request.preview.text, !request.preview.expired else {
            throw LiveError("The Gmail recipient or draft changed. Review it again.")
        }
        try stillApproved()
        try DesktopAX.press(now.button)
        draft = nil
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(150))
            guard try current() == now.thread, let web else { return false }
            if editor(in: try mainContent()) == nil,
                descendants(web, limit: 1800, skipWeb: true).contains(where: {
                    $0.role == "AXStaticText" && [$0.label, $0.value].contains { $0.cleaned == "message sent" }
                }) { return true }
        }
        return false
    }

    #if LIVE_TRIAL
    func rebindTrialDraft(expected body: String) throws -> GmailAddress {
        let thread = try current()
        guard let field = editor(in: try mainContent()),
            normalized(GmailReplyText(field.value).authored) == normalized(body), !body.isEmpty else {
            throw LiveError("The open reply doesn’t match the prior test draft.")
        }
        draft = (thread, field.ax, body, GmailReplyText(field.value).quote)
        return thread
    }
    #endif

    private func matchesDraft(_ current: String, body: String, quote: String) -> Bool {
        let reply = GmailReplyText(current)
        return normalized(reply.authored) == normalized(body) && normalized(reply.quote) == normalized(quote)
    }
    private func normalized(_ body: String) -> String {
        body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func press(_ node: AXUIElement) throws {
        guard AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else {
            throw LiveError("Safari didn’t activate that Gmail control.")
        }
    }

    private func replace(field: MailElement, reply: GmailReplyText, body: String, thread: GmailAddress) async throws {
        let app = AXUIElementCreateApplication(pid)
        func focused() -> Bool {
            guard let element = axValue(app, "AXFocusedUIElement"),
                CFGetTypeID(element) == AXUIElementGetTypeID() else { return false }
            var cursor: AXUIElement? = (element as! AXUIElement)
            for _ in 0..<10 {
                guard let current = cursor else { break }
                if CFEqual(current, field.ax) { return true }
                cursor = DesktopAX.element(current, "AXParent")
            }
            return false
        }
        if !focused() {
            AXUIElementSetAttributeValue(field.ax, "AXFocused" as CFString, kCFBooleanTrue)
            try await Task.sleep(for: .milliseconds(140))
        }
        if !focused(), try current() == thread, let window,
            let live = editor(in: try mainContent()), CFEqual(live.ax, field.ax) {
            try DesktopAX.click(DesktopAX.frame(field.ax), in: DesktopAX.frame(window), pid: pid, expected: field.ax)
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(100))
                if focused() { break }
            }
        }
        guard focused(), try current() == thread else {
            throw LiveError("I couldn’t focus Gmail’s reply body.")
        }
        // AXValue can include Gmail's rendered quotation. Replace only the authored prefix.
        let text = reply.authored.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = text.isEmpty ? 0 : reply.authored.utf16.count
        if !reply.quote.isEmpty || length > 0 {
            var desired = CFRange(location: 0, length: length)
            guard let range = AXValueCreate(.cfRange, &desired),
                AXUIElementSetAttributeValue(field.ax, "AXSelectedTextRange" as CFString, range) == .success,
                let raw = axValue(field.ax, "AXSelectedTextRange"), CFGetTypeID(raw) == AXValueGetTypeID()
            else { throw LiveError("I couldn’t select just the reply in Safari.") }
            var selection = CFRange()
            guard AXValueGetValue(raw as! AXValue, .cfRange, &selection), selection.location == 0,
                selection.length == length,
                normalized(axValue(field.ax, "AXSelectedText") as? String ?? "") == normalized(text) else {
                throw LiveError("I couldn’t verify the reply selection in Safari.")
            }
        }
        try Task.checkCancellation()
        guard focused(), try current() == thread else { throw LiveError("The Gmail draft lost focus.") }
        let clipboard = NSPasteboard.general
        let original = (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        clipboard.clearContents()
        clipboard.setString(reply.quote.isEmpty ? body : body + "\n\n", forType: .string)
        let pasteChange = clipboard.changeCount
        defer {
            if clipboard.changeCount == pasteChange {
                clipboard.clearContents()
                if !original.isEmpty { clipboard.writeObjects(original) }
            }
        }
        guard focused(), try current() == thread else { throw LiveError("The Gmail draft lost focus.") }
        try key(UInt16(kVK_ANSI_V))
        try? await Task.sleep(for: .milliseconds(350))
    }

    private func key(_ code: CGKeyCode) throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
                throw LiveError("Safari didn’t accept the editing shortcut.")
            }
            event.flags = .maskCommand
            DesktopAX.markSynthetic(event)
            event.postToPid(pid)
        }
    }
}

private extension Set {
    var only: Element? { count == 1 ? first : nil }
}
