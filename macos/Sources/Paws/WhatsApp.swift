import AppKit
import ApplicationServices
import Carbon

struct WhatsAppConversation: @unchecked Sendable {
    let window: DesktopWindow
    let header: DesktopNode
    let composer: DesktopNode
    let messages: [String]
    let send: DesktopNode?

    var recipient: String { WhatsAppCopy.clean(header.label) }
    var selfChat: Bool { WhatsAppCopy.isSelf(recipient) }
    var body: String { WhatsAppCopy.clean(composer.value) }
}

enum WhatsAppCopy {
    static func clean(_ text: String) -> String {
        String(text.unicodeScalars.filter { ![0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C,
            0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069].contains($0.value) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func isSelf(_ label: String) -> Bool {
        clean(label).cleaned.matches(#"\(you\)(?:$|[ ,])|\bmessage yourself\b"#)
    }
    static func selfRequest(_ contact: String) -> Bool {
        ["myself", "my self", "my notes", "self", "my self chat", "self chat", "message yourself", "me"].contains(contact.cleaned)
    }
    static func exactContact(_ label: String, request: String) -> Bool {
        let name = clean(label).cleaned
        let wanted = clean(request).cleaned
        return !wanted.isEmpty && (name == wanted || (selfRequest(wanted) && isSelf(label)))
    }
}

@MainActor final class WhatsAppControl {
    let surface: DesktopSurface
    private struct Draft {
        let conversation: WhatsAppConversation
        let text: String
    }
    private struct Pending {
        let draft: Draft
        let preview: DeliveryReview
        let send: DesktopNode
    }
    private var draft: Draft?
    private var pending: Pending?
    var hasDraft: Bool { draft != nil }
    init(surface: DesktopSurface) { self.surface = surface }

    func conversation() async throws -> WhatsAppConversation {
        let snapshot = try await surface.snapshot()
        guard snapshot.target.app == .whatsapp else { throw LiveError("Open WhatsApp first.") }
        let headers = snapshot.nodes.filter { $0.identifier == "NavigationBar_HeaderViewButton" && $0.role == "AXButton" }
        let composers = snapshot.nodes.filter { $0.identifier == "ChatBar_ComposerTextView" && $0.editable }
        guard headers.count == 1, composers.count == 1, let header = headers.first, let composer = composers.first,
            !header.label.isEmpty else { throw LiveError("Open a WhatsApp conversation first.") }
        var messages: [String] = []
        let viewport = DesktopAX.frame(snapshot.target.ax)
        for node in snapshot.nodes where node.identifier == "WAMessageBubbleTableViewCell" {
            let frame = DesktopAX.frame(node.ax)
            guard !frame.isEmpty, viewport.intersects(frame) else { continue }
            let label = WhatsAppCopy.clean([node.value, node.description, node.title].first { !$0.isEmpty } ?? "")
            if !label.isEmpty {
                messages.append(String(label.prefix(600)))
            }
        }
        let sends = snapshot.nodes.filter {
            $0.role == "AXButton" && $0.enabled &&
            ($0.identifier == "ChatBar_SendButton" || ($0.identifier.hasPrefix("ChatBar_") && $0.named("Send")))
        }
        return WhatsAppConversation(window: snapshot.target, header: header, composer: composer,
            messages: Array(messages.suffix(20)), send: sends.count == 1 ? sends.first : nil)
    }

    func openChat(_ query: String) async throws -> String {
        let window = try surface.validate()
        guard window.app == .whatsapp, query.count >= 2, query.count <= 100 else {
            throw LiveError("Say the full WhatsApp contact name.")
        }
        if let current = try? await conversation(), WhatsAppCopy.exactContact(current.recipient, request: query) {
            return current.recipient
        }
        pending = nil
        let receipt = surface.beginTransition()
        defer { surface.endTransition(receipt) }
        var picker = try? await waitForPicker(window, receipt: receipt, attempts: 1)
        if picker == nil {
            let start = try await surface.inspect(window)
            guard let newChat = start.nodes.first(where: { $0.identifier == "NavigationBar_NewChatButton" && $0.role == "AXButton" }) else {
                throw LiveError("Open the WhatsApp Chats view first.")
            }
            _ = try surface.validate()
            try DesktopAX.press(newChat.ax)
            picker = try await waitForPicker(window, receipt: receipt)
        }
        guard var picker else { throw LiveError("WhatsApp contact picker unavailable.") }
        if !WhatsAppCopy.selfRequest(query) {
            guard let field = picker.nodes.first(where: { $0.identifier == "PickerView_SearchBar" && $0.editable }) else {
                throw LiveError("I couldn't find the WhatsApp contact search field.")
            }
            let focused = try surface.focusedWindow(in: window, transition: receipt)
            try surface.adopt(focused, transition: receipt)
            try await surface.paste(query, in: field, replace: field.value)
            try await Task.sleep(for: .milliseconds(250))
            picker = try await waitForPicker(window, receipt: receipt)
        }
        func contact(in snapshot: DesktopSnapshot) -> DesktopNode? {
            let matches = snapshot.nodes.filter { $0.identifier == "PickerView_ContactCell" && $0.role == "AXButton" &&
                WhatsAppCopy.exactContact($0.label, request: query) }
            return matches.count == 1 ? matches.first : nil
        }
        guard let selected = contact(in: picker) else { throw LiveError("No unique exact WhatsApp contact match.") }
        let actual = try await waitForPicker(window, receipt: receipt)
        guard let live = contact(in: actual), CFEqual(live.ax, selected.ax) else {
            throw LiveError("The contact results changed. Try the name again.")
        }
        _ = try surface.focusedWindow(in: window, transition: receipt)
        surface.onDispatch()
        try? DesktopAX.press(live.ax)
        for attempt in 0..<24 {
            try await Task.sleep(for: .milliseconds(160))
            guard let next = try? surface.focusedWindow(in: window, transition: receipt) else { continue }
            let snapshot = try await surface.inspect(next)
            if let header = snapshot.nodes.first(where: { $0.identifier == "NavigationBar_HeaderViewButton" }),
                WhatsAppCopy.exactContact(header.label, request: query),
                snapshot.nodes.contains(where: { $0.identifier == "ChatBar_ComposerTextView" }) {
                try surface.adopt(next, transition: receipt)
                return WhatsAppCopy.clean(header.label)
            }
            if attempt == 5, let still = contact(in: (try? await waitForPicker(window, receipt: receipt, attempts: 1)) ?? snapshot) {
                _ = try surface.focusedWindow(in: window, transition: receipt)
                try DesktopAX.click(DesktopAX.frame(still.ax), in: DesktopAX.frame(actual.target.ax), pid: window.pid, expected: still.ax)
            }
        }
        throw LiveError("I couldn't verify the WhatsApp conversation opened.")
    }

    private func waitForPicker(_ window: DesktopWindow, receipt: UUID, attempts: Int = 20) async throws -> DesktopSnapshot {
        for _ in 0..<attempts {
            try Task.checkCancellation()
            guard let focused = try? surface.focusedWindow(in: window, transition: receipt) else {
                try await Task.sleep(for: .milliseconds(120))
                continue
            }
            let app = AXUIElementCreateApplication(window.pid)
            let roots = [focused.ax, window.ax] +
                (axValue(window.ax, "AXSheets") as? [AXUIElement] ?? []) +
                (axValue(app, "AXWindows") as? [AXUIElement] ?? [])
            for root in roots {
                let candidate = DesktopWindow(app: .whatsapp, pid: window.pid, ax: root)
                let snapshot = try await surface.inspect(candidate)
                if snapshot.nodes.contains(where: { $0.identifier == "PickerView_SearchBar" }) {
                    return snapshot
                }
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        throw LiveError("I couldn't verify the WhatsApp contact picker.")
    }

    func previousDraft(_ chat: WhatsAppConversation) throws -> String {
        guard let draft, sameChat(draft.conversation, chat), chat.composer.value == draft.conversation.composer.value else {
            throw LiveError("The WhatsApp draft changed or belongs to another conversation.")
        }
        return draft.text
    }

    #if LIVE_TRIAL
    func adoptSelfChatTestDraft(_ chat: WhatsAppConversation) throws {
        guard chat.selfChat, chat.body.localizedCaseInsensitiveContains("paws"),
            chat.body.localizedCaseInsensitiveContains("test"), chat.body.count < 120 else {
            throw LiveError("An existing draft was left untouched.")
        }
        draft = Draft(conversation: chat, text: chat.body)
    }
    #endif

    func writeDraft(_ text: String, in chat: WhatsAppConversation, revising: Bool) async throws {
        pending = nil
        let live = try await conversation()
        guard sameChat(chat, live) else { throw LiveError("The WhatsApp conversation changed.") }
        let old: String?
        if revising {
            old = try previousDraft(live)
        } else {
            guard live.body.isEmpty else { throw LiveError("The reply box already contains a draft.") }
            old = nil
        }
        try await surface.paste(text, in: live.composer, replace: old)
        for _ in 0..<6 {
            let updated = try await conversation()
            guard sameChat(live, updated) else { throw LiveError("The WhatsApp conversation changed during editing.") }
            if updated.body == WhatsAppCopy.clean(text) {
                draft = Draft(conversation: updated, text: updated.body)
                return
            }
            try await Task.sleep(for: .milliseconds(90))
        }
        throw LiveError("I couldn't verify the draft text in WhatsApp.")
    }

    func review() async throws -> DeliveryReview {
        let chat = try await conversation()
        let body = try previousDraft(chat)
        guard !body.isEmpty, let send = chat.send else { throw LiveError("I couldn't verify WhatsApp's Send control.") }
        let preview = DeliveryReview(app: "WhatsApp", account: "Linked WhatsApp account",
            recipient: chat.recipient, text: body)
        pending = Pending(draft: Draft(conversation: chat, text: body), preview: preview, send: send)
        return preview
    }

    func revoke() { pending = nil }

    func approve(_ id: UUID, stillApproved: @MainActor () throws -> Void) async throws -> Bool {
        guard let proposal = pending, proposal.preview.id == id, !proposal.preview.expired else {
            throw LiveError("The WhatsApp review expired. Request a new review.")
        }
        // Consume the approval before dispatch. A failed or uncertain send is never retried.
        pending = nil
        let current = try await conversation()
        guard sameChat(proposal.draft.conversation, current), current.body == proposal.preview.text,
            current.composer.value == proposal.draft.conversation.composer.value,
            let send = current.send, CFEqual(send.ax, proposal.send.ax), !proposal.preview.expired else {
            throw LiveError("The recipient or draft changed. Review it again.")
        }
        _ = try surface.validate()
        guard WhatsAppCopy.clean(axValue(current.header.ax, "AXDescription") as? String ?? current.header.label)
                == proposal.preview.recipient,
            (axValue(current.composer.ax, "AXValue") as? String ?? "") == current.composer.value else {
            throw LiveError("The WhatsApp draft changed before sending.")
        }
        try stillApproved()
        try DesktopAX.press(send.ax)
        draft = nil
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(150))
            let after = try await conversation()
            guard sameChat(current, after) else { return false }
            if after.body.isEmpty,
                after.messages.filter({ $0.contains(proposal.preview.text) }).count >
                current.messages.filter({ $0.contains(proposal.preview.text) }).count {
                return true
            }
        }
        return false
    }

    private func sameChat(_ expected: WhatsAppConversation, _ actual: WhatsAppConversation) -> Bool {
        expected.window.pid == actual.window.pid && CFEqual(expected.window.ax, actual.window.ax) &&
            CFEqual(expected.header.ax, actual.header.ax) && CFEqual(expected.composer.ax, actual.composer.ax) &&
            expected.recipient == actual.recipient
    }
}
