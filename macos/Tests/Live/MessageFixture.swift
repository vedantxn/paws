import AppKit
import ApplicationServices
import Carbon

extension Integration {
    /// Real self-chat draft and review. The test never calls approve().
    @MainActor static func messageFixture() async throws {
        let app = DesktopApp.whatsapp
        let previousForeground = NSWorkspace.shared.frontmostApplication
        let previouslyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundle)
        let surface = DesktopSurface()
        let control = WhatsAppControl(surface: surface)
        let initial = "Paws local workflow check: draft only."
        let revised = "Paws local workflow check: revised draft only."
        var ownedText: String?
        var recipient: String?
        func cleanup() async {
            control.revoke()
            if let body = ownedText, let chat = try? await control.conversation(),
                chat.selfChat, chat.recipient == recipient, chat.body == body,
                (try? control.previousDraft(chat)) == body {
                // Remove only the exact disposable draft that this run wrote.
                if let field = try? surface.focus(chat.composer) {
                    let application = AXUIElementCreateApplication(chat.window.pid)
                    try? DesktopAX.key(UInt16(kVK_ANSI_A), flags: .maskCommand, pid: chat.window.pid)
                    try? await Task.sleep(for: .milliseconds(80))
                    if DesktopAX.element(application, "AXFocusedUIElement").map({ CFEqual($0, field) }) == true,
                        axValue(field, "AXSelectedText") as? String == body,
                        (try? surface.validate()) != nil {
                        try? DesktopAX.key(UInt16(kVK_Delete), pid: chat.window.pid)
                        try? await Task.sleep(for: .milliseconds(120))
                        if let cleared = try? await control.conversation(), cleared.body.isEmpty {
                            ownedText = nil
                            log("MESSAGE disposable draft removed")
                        }
                    }
                }
            }
            if let target = surface.target, (try? surface.validate()) != nil {
                if previouslyRunning.isEmpty { NSRunningApplication(processIdentifier: target.pid)?.terminate() }
                previousForeground?.activate()
            }
            surface.clear()
        }
        do {
            try await surface.open(app)
            let start = ContinuousClock.now
            let name = try await control.openChat("my self chat")
            let chat = try await control.conversation()
            guard chat.selfChat, chat.recipient == name, chat.body.isEmpty else {
                throw LiveError("Self chat is unavailable or contains a pre-existing draft. Existing content was preserved.")
            }
            recipient = name
            try await control.writeDraft(initial, in: chat, revising: false)
            ownedText = initial
            let current = try await control.conversation()
            try await control.writeDraft(revised, in: current, revising: true)
            ownedText = revised
            let preview = try await control.review()
            guard preview.recipient == name, preview.text == revised, preview.app == "WhatsApp" else {
                throw LiveError("Message preview did not match the exact revised text and self-chat recipient.")
            }
            log("MESSAGE exact self-chat recipient and revised draft verified \(start.duration(to: .now))")
            await cleanup()
            guard ownedText == nil else { throw LiveError("The test draft needs manual cleanup.") }
        } catch {
            await cleanup()
            throw error
        }
    }
}
