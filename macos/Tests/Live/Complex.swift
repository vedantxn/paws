import AppKit
import ApplicationServices

extension Integration {
    @available(macOS 26, *)
    @MainActor static func complexTrials(
        ui: Live, session: LiveSession, command: (String) async throws -> Void
    ) async throws -> Bool {
        var passed = 0
        var attempted = 0
        var commands = 0
        var verified = 0
        let staged = CommandLine.arguments.contains("--staged")
        let args = CommandLine.arguments
        let selection = args.firstIndex(of: "--workflows").flatMap { args.dropFirst($0 + 1).first }
        let selected = Set(selection?.split(separator: ",").compactMap { Int($0) } ?? [])
        var workflowIndex = 0
        func step(_ label: String, _ words: String, verify: () async throws -> Bool) async throws {
            commands += 1
            let start = ContinuousClock.now
            do {
                try await command(words)
                guard try await verify() else { throw LiveError("Verification failed") }
                verified += 1
                log("  PASS \(label) · \(start.duration(to: .now))")
            } catch {
                log("  FAIL \(label) · \(start.duration(to: .now)) · \(ui.status) · \(ui.completed)")
                log("    Foreground: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown") · microphone: \(ui.listening) · paused: \(ui.paused)")
                throw error
            }
        }
        func workflow(_ name: String, body: () async throws -> Void) async {
            workflowIndex += 1
            guard selected.isEmpty || selected.contains(workflowIndex) else { return }
            attempted += 1
            let start = ContinuousClock.now
            log("WORKFLOW \(workflowIndex) \(name)")
            do {
                try await body()
                passed += 1
                log("END PASS · \(start.duration(to: .now))")
            } catch {
                log("END FAIL · \(start.duration(to: .now))")
            }
        }
        func snapshot() async throws -> DesktopSnapshot { try await session.desktop.snapshot() }
        func activate(_ app: DesktopApp) async throws {
            try await step("activate \(app.name)", "Open \(app.name).") {
                try await snapshot().target.app == app
            }
        }
        func address() async throws -> URL? {
            let state = try await snapshot()
            guard let document = state.nodes.first(where: { $0.role == "AXWebArea" }) else { return nil }
            return DesktopAX.url(document.ax)
        }
        func folder(_ name: String) async throws -> Bool {
            let state = try await snapshot()
            return state.target.app == .finder && (DesktopAX.url(state.target.ax)?.lastPathComponent == name ||
                (axValue(state.target.ax, "AXTitle") as? String) == name)
        }
        func note(_ expected: String) async throws -> Bool {
            let state = try await snapshot()
            return !expected.isEmpty && state.target.app == .textedit && state.nodes.contains {
                $0.role == "AXTextArea" && axValue($0.ax, "AXValue") as? String == expected
            }
        }
        func grounded(_ answer: String, in source: String) -> Bool {
            let ignored: Set<String> = ["information", "visible", "message", "messages", "content", "summary",
                "folder", "files", "there", "these", "about", "using", "following", "shows", "appears"]
            func terms(_ text: String) -> Set<String> {
                Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count > 4 && !ignored.contains($0) })
            }
            return !terms(answer).intersection(terms(source)).isEmpty
        }

        await workflow("Safari research, summarize the source, create a note") {
            if staged { try await activate(.safari) }
            try await step("open Safari and search", staged ? "Search for NASA Mars missions." : "Open Safari and search for NASA Mars missions.") {
                guard let url = try await address() else { return false }
                return Navigation.isSearch(url.absoluteString) && url.absoluteString.lowercased().contains("mars")
            }
            try await step("follow first result", "Open the first result.") {
                guard let url = try await address() else { return false }
                return !Navigation.isSearch(url.absoluteString) && ui.completed == "Safari link opened"
            }
            let source = try session.desktop.visibleText(try await snapshot())
            try await step("summarize two facts", "Summarize two facts about Mars missions from this page.") {
                let refreshed = try session.desktop.visibleText(try await snapshot())
                let matched = grounded(ui.answer, in: source + "\n" + refreshed)
                log("    Source evidence: \(source.count) initially visible characters, \(refreshed.count) after reading; factual-word overlap: \(matched)")
                return ui.completed == "Safari window read" && matched
            }
            let summary = ui.answer
            try await step("copy exact answer to TextEdit", "Put that summary in a new TextEdit note.") {
                try await note(summary)
            }
        }

        await workflow("Finder, inspect real items and copy inventory into a note") {
            if staged { try await activate(.finder) }
            try await step("open Downloads", staged ? "Open my Downloads folder." : "Open Finder and open my Downloads folder.") { try await folder("Downloads") }
            let source = try session.desktop.visibleText(try await snapshot())
            try await step("list visible items", "Summarize the visible files. Include three exact filenames if available.") {
                ui.completed == "Finder window read" && grounded(ui.answer, in: source)
            }
            let summary = ui.answer
            try await step("transfer inventory to TextEdit", "Put that summary in a new TextEdit note.") {
                try await note(summary)
            }
        }

        await workflow("Finder, locate and select an actual visible file") {
            try await activate(.finder)
            try await step("return to Downloads", "Open my Downloads folder.") { try await folder("Downloads") }
            let state = try await snapshot()
            let items = state.nodes.filter { ["AXRow", "AXCell", "AXImage"].contains($0.role) &&
                $0.label.matches(#"\.[a-zA-Z0-9]{2,5}$"#) && $0.label.count < 80 }
            guard let item = items.first(where: { candidate in
                items.filter { $0.named(candidate.label) }.count == 1
            }) else { throw LiveError("No unique visible filename in the current view") }
            try await step("select a real file by its name", "Select file \(item.label).") {
                let updated = try await snapshot()
                return updated.nodes.contains { $0.named(item.label) && (axValue($0.ax, "AXSelected") as? Bool == true) }
            }
        }

        await workflow("WhatsApp self-chat summary and draft editing across apps") {
            if staged { try await activate(.whatsapp) }
            try await step("find self-chat", staged ? "Find my self chat." : "Open WhatsApp and find my self chat.") {
                try await session.whatsapp.conversation().selfChat
            }
            let original = try await session.whatsapp.conversation()
            try await step("summarize messages", "Summarize the last few messages.") {
                ui.completed == "WhatsApp conversation read" && grounded(ui.answer, in: original.messages.joined(separator: " "))
            }
            let summary = ui.answer
            try await step("transfer summary to TextEdit", "Put that summary in a new TextEdit note.") {
                try await note(summary)
            }
            if staged { try await activate(.whatsapp) }
            try await step("return to same chat", staged ? "Find my self chat." : "Open WhatsApp and find my self chat.") {
                let chat = try await session.whatsapp.conversation()
                return chat.selfChat && chat.recipient == original.recipient
            }
            let existing = try await session.whatsapp.conversation()
            if existing.body.isEmpty {
                try await step("draft test message", "Draft a message saying Paws is testing local drafts on this Mac today.") {
                    let chat = try await session.whatsapp.conversation()
                    return chat.body.localizedCaseInsensitiveContains("Paws") && chat.selfChat
                }
            } else {
                try session.adoptWhatsAppTestDraft(existing)
                log("  Reused existing verified Paws self-chat test draft")
            }
            let previous = try await session.whatsapp.conversation().body
            let revision = previous.count > 28 ? "Make it shorter and say Paws test on this Mac." : "Revise the draft to say Paws completed today's local test on this Mac."
            try await step("revise same unsent draft", revision) {
                let chat = try await session.whatsapp.conversation()
                return chat.selfChat && chat.body != previous && !chat.body.isEmpty
            }
            let revised = try await session.whatsapp.conversation()
            try await step("review recipient and exact text", "Send it.") {
                ui.sendReview?.recipient == revised.recipient && ui.sendReview?.text == revised.body
            }
            let review = ui.sendReview
            try await step("cancel send and verify it remains unsent", "Cancel send.") {
                let chat = try await session.whatsapp.conversation()
                if let review { ui.confirmSend(review.id) }
                return ui.sendReview == nil && chat.body == revised.body && chat.messages == revised.messages
            }
        }

        await workflow("Gmail, read a signed-in conversation and prepare a local reply") {
            try await step("open Gmail in Safari", "Check my Gmail in Safari.") {
                (try? session.mail.current()) != nil && ui.completed.hasPrefix("Gmail")
            }
            if try session.mail.current().thread == nil {
                let inbox = try session.mail.inbox()
                log("  Inbox accessible, \(inbox.count) rows, \(inbox.subjects.count) readable subjects")
                guard let subject = inbox.subjects.first(where: {
                    $0.matches("(?i)webinar|workshop|training|recording|update|invitation|meeting|announcement|newsletter|welcome|notes|community") &&
                    !$0.matches("(?i)password|verification|security|payment|invoice|receipt|bank|medical|tax")
                }) else {
                    log("  Test fixture unavailable: no routine subject in the visible inbox.")
                    throw LiveError("No suitable thread for a test reply")
                }
                try await step("open a routine event thread", "Open the Gmail thread about \(subject).") {
                    (try? session.mail.readThread()) != nil && ui.completed == "Gmail conversation open"
                }
            }
            let (thread, body) = try session.mail.readThread()
            guard body.count >= 12 else { throw LiveError("Empty thread") }
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--expected-draft").flatMap { args.dropFirst($0 + 1).first }
            let expectedPaths = path.map { [$0 + ".paws04", $0] } ?? []
            let oldDraft = expectedPaths.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.first {
                (try? session.rebindTrialDraft(expected: $0)) != nil
            }
            let event = body.matches("(?i)webinar|workshop|training|recording")
            if oldDraft == nil {
                try await step("draft a courteous reply", event ? "Draft a reply asking if a recording will be available." : "Draft a short reply thanking them for the update, without making a commitment.") {
                    guard let text = try? session.mail.verifyDraft() else { return false }
                    return !text.isEmpty && (!event || text.localizedCaseInsensitiveContains("recording"))
                }
            }
            let previous = try session.mail.verifyDraft()
            try await step("revise without changing conversation", event ? "Make it shorter and friendlier. Keep the question about the recording." : "Rewrite the draft in one friendly sentence. Thank them for the update.") {
                let body = try session.mail.verifyDraft()
                return thread == (try session.mail.current()) && previous != body && !body.isEmpty && (!event || body.localizedCaseInsensitiveContains("recording"))
            }
            let revised = try session.mail.verifyDraft()
            if let path { try? revised.write(toFile: path + ".paws04", atomically: true, encoding: .utf8) }
            try await step("transfer actual Gmail draft to TextEdit", "Put that draft in a new TextEdit note.") {
                try await note(revised)
            }
        }

        await workflow("Finder correction and a new document in a single command") {
            if staged { try await activate(.finder) }
            try await step("open corrected folder", staged ? "Open my Downloads folder, actually open my Documents folder." : "Open Finder and open my Downloads folder, actually open my Documents folder.") {
                try await folder("Documents")
            }
            let text = "Paws cross-app test. Documents folder checked."
            try await step("create a note with requested text", "Create a new note with \(text)") {
                if args.contains("--recorded") {
                    let current = try await snapshot()
                    return current.target.app == .textedit && current.nodes.contains {
                        $0.role == "AXTextArea" && $0.value.cleaned == text.cleaned
                    }
                }
                return try await note(text)
            }
        }

        await workflow("General desktop task beyond the existing adapters") {
            try await step("open Calculator and calculate", "Open Calculator and calculate 1847 times 29.") {
                guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.calculator",
                    let window = try? axWindow(app.processIdentifier, browser: "Calculator") else { return false }
                let result = try DesktopAX.scan(DesktopWindow(app: .textedit, pid: app.processIdentifier, ax: window))
                return result.nodes.contains { $0.label.replacingOccurrences(of: ",", with: "").contains("53563") }
            }
        }
        if args.contains("--held-out") {
            await workflow("Calendar, inspect current view and summarize") {
                guard let app = DesktopApp.allCases.first(where: { $0.bundle == "com.apple.iCal" }) else { throw LiveError("Calendar unavailable") }
                try await activate(app)
                let source = try session.desktop.visibleText(try await snapshot())
                try await step("read Calendar", "Summarize the current calendar view.") {
                    ui.completed == "\(app.name) window read" && grounded(ui.answer, in: source)
                }
            }
            await workflow("Notes, inspect real note list") {
                guard let app = DesktopApp.allCases.first(where: { $0.bundle == "com.apple.Notes" }) else { throw LiveError("Notes unavailable") }
                try await activate(app)
                let source = try session.desktop.visibleText(try await snapshot())
                try await step("read Notes", "Summarize the visible note titles.") {
                    ui.completed == "\(app.name) window read" && grounded(ui.answer, in: source)
                }
            }
            await workflow("Preview, open a local document and transfer its contents") {
                guard let app = DesktopApp.allCases.first(where: { $0.bundle == "com.apple.Preview" }) else { throw LiveError("Preview unavailable") }
                let directory = FileManager.default.temporaryDirectory.appending(path: "Paws-Preview-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: directory) }
                let file = directory.appending(path: "Paws Research Fixture.pdf")
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
                view.string = "Research fixture: Jupiter has rings. Saturn has rings too."
                view.font = NSFont.systemFont(ofSize: 24)
                try view.dataWithPDF(inside: view.bounds).write(to: file)
                try await activate(app)
                try await step("open fixture", "Open \(file.path)") { ui.completed == "\(app.name) document opened" }
                try await step("read two planets", "Summarize the two planets in this document.") {
                    ui.answer.localizedCaseInsensitiveContains("Jupiter") && ui.answer.localizedCaseInsensitiveContains("Saturn")
                }
                let answer = ui.answer
                try await step("transfer Preview summary", "Put that summary in a new TextEdit note.") { try await note(answer) }
            }
        }
        log("COMPLEX SCORE \(passed)/\(attempted) workflows · \(verified)/\(commands) attempted commands verified")
        return attempted > 0 && passed == attempted
    }
}
