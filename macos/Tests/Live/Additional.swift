import Foundation

extension Integration {
    @MainActor static func additionalTrials(
        ui: Live, browser: any Browsing, acoustic: Bool, command: (String) async throws -> Void
    ) async throws {
        struct Check {
            let words: String
            let verify: (URL, [String]) -> Bool
        }
        let cases: [(String, [Check])] = [
            ("Octopus article and Anatomy section", [
                Check(words: "Find the Wikipedia article about octopus and show me anatomy.") {
                    $0.host == "en.wikipedia.org" && $0.path == "/wiki/Octopus"
                        && $1.contains { $0.localizedCaseInsensitiveContains("Revealed · Anatomy") }
                },
            ]),
            ("Python tutorial and Back", [
                Check(words: "Find the official Python documentation and open tutorial.") {
                    url, _ in url.host == "docs.python.org" && url.path.contains("/tutorial")
                },
                Check(words: "Go back.") {
                    url, _ in url.host == "docs.python.org" && !url.path.contains("/tutorial")
                },
            ]),
            ("Flexbox basics on MDN", [
                Check(words: "Find the MDN flexbox guide and open basic concepts of flexbox.") {
                    url, _ in url.host == "developer.mozilla.org" && url.path.localizedCaseInsensitiveContains("basic_concepts")
                },
            ]),
            ("Open result two, return, then open result one", [
                Check(words: "Search for how rainbows form and open the second result.") {
                    !Navigation.isSearch($0.absoluteString) && $1.contains { $0.contains("result(2) ·") }
                },
                Check(words: "Go back.") {
                    Navigation.isSearch($0.absoluteString) && $1.contains { $0.contains("back ·") }
                },
                Check(words: "Open the first result.") {
                    !Navigation.isSearch($0.absoluteString) && $1.contains { $0.contains("result(1) ·") }
                },
            ]),
            ("Correct Yosemite to Yellowstone mid-sentence", [
                Check(words: "Search for things to do in Yosemite, actually Yellowstone, and open the first result.") {
                    !Navigation.isSearch($0.absoluteString) && !$1.contains { $0.contains("search(") && $0.contains("yosemite") }
                        && $1.contains { $0.contains("search(") && $0.contains("yellowstone") }
                        && $1.contains { $0.contains("result(1) ·") }
                },
            ]),
            ("Change a pending search while paused", [
                Check(words: "Search for red pandas, hold on.") { _, events in
                    !events.contains { $0.contains("search(") }
                },
                Check(words: "Actually, snow leopards.") { _, events in
                    !events.contains { $0.contains("search(") }
                },
                Check(words: "Continue.") {
                    Navigation.isSearch($0.absoluteString) && $1.contains { $0.contains("search(\"snow leopards\")") }
                },
            ]),
        ]
        let args = CommandLine.arguments
        let selected: [(String, [Check])]
        if let i = args.firstIndex(of: "--more-from"), let value = args.dropFirst(i + 1).first,
            let task = Int(value), (1...cases.count).contains(task) {
            selected = Array(cases.dropFirst(task - 1))
        } else {
            selected = cases
        }
        var passed = 0
        for (name, checks) in selected {
            log("TASK \(name)")
            let started = ContinuousClock.now
            var success = true
            var visited = [String]()
            for (index, check) in checks.enumerated() {
                let marker = ui.events.first
                try await command(check.words)
                let address = browser.opened ? try browser.current() : "about:blank"
                let events = Array(ui.events.prefix { $0 != marker }.reversed())
                let pauseOK = name != "Change a pending search while paused" || ui.paused == (index < 2)
                let distinct = name != "Open result two, return, then open result one" || index < 2 || visited.first != address
                let ok = URL(string: address).map { check.verify($0, events) } == true && pauseOK && distinct
                visited.append(address)
                success = success && ok
                let result = acoustic ? " | \(URL(string: address)?.host ?? "Chrome idle")" : " | \(ui.status) | \(address)"
                log("  \(ok ? "PASS" : "FAIL") \(check.words)" + result)
                if !acoustic {
                    for event in events where !event.contains("Heard ·") { log("    \(event)") }
                }
                if !ok && !ui.paused { break }
            }
            if success { passed += 1 }
            log("END \(success ? "PASS" : "FAIL") \(name) · \(started.duration(to: .now))")
        }
        log("Additional tasks \(passed)/\(selected.count)")
    }
}
