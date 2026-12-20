import Foundation

extension Integration {
    @MainActor static func longerTrials(
        ui: Live, browser: any Browsing, command: (String) async throws -> Void
    ) async throws {
        struct Check {
            let words: String
            let verify: (URL, [String]) -> Bool
        }
        func page(_ domain: String, _ path: String) -> (URL, [String]) -> Bool {
            { url, _ in url.host == domain && url.path.lowercased().contains(path) }
        }
        func section(_ domain: String, _ path: String, _ heading: String) -> (URL, [String]) -> Bool {
            { url, events in
                page(domain, path)(url, events) && events.contains {
                    $0.contains("Revealed ·") && $0.localizedCaseInsensitiveContains(heading)
                }
            }
        }
        func action(_ name: String) -> (URL, [String]) -> Bool {
            { _, events in events.contains { $0.contains(name + " ·") && $0.hasSuffix(" ms") } }
        }
        let workflows: [(String, [Check])] = [
            ("Python docs, multi-turn", [
                Check(words: "Find the official Python documentation and open tutorial.", verify: page("docs.python.org", "/tutorial")),
                Check(words: "Open errors and exceptions.", verify: page("docs.python.org", "/tutorial/errors.html")),
                Check(words: "Show me handling exceptions.", verify: section("docs.python.org", "/tutorial/errors.html", "handling exceptions")),
                Check(words: "Go back.", verify: page("docs.python.org", "/tutorial/index.html")),
                Check(words: "Open classes.", verify: page("docs.python.org", "/tutorial/classes.html")),
                Check(words: "Show me inheritance.", verify: section("docs.python.org", "/tutorial/classes.html", "inheritance")),
            ]),
            ("Solar System, two planets", [
                Check(words: "Find the Wikipedia article about the solar system and open Jupiter.", verify: page("en.wikipedia.org", "/wiki/jupiter")),
                Check(words: "Show me atmosphere.", verify: section("en.wikipedia.org", "/wiki/jupiter", "atmosphere")),
                Check(words: "Go back.", verify: page("en.wikipedia.org", "/wiki/solar_system")),
                Check(words: "Open Saturn.", verify: page("en.wikipedia.org", "/wiki/saturn")),
                Check(words: "Show me rings.", verify: section("en.wikipedia.org", "/wiki/saturn", "ring")),
            ]),
            ("Compare two explanations for why leaves change color", [
                Check(words: "Search for why leaves change color and open the third result.", verify: action("result(3)")),
                Check(words: "Scroll down.", verify: action("scroll(-1)")),
                Check(words: "Go back.") {
                    Navigation.isSearch($0.absoluteString) && action("back")($0, $1)
                },
                Check(words: "Open the second result.", verify: action("result(2)")),
                Check(words: "Scroll down.", verify: action("scroll(-1)")),
            ]),
            ("Python docs in one utterance", [
                Check(words: "Find the official Python documentation, open the tutorial, open errors and exceptions, and show me handling exceptions.",
                      verify: section("docs.python.org", "/tutorial/errors.html", "handling exceptions")),
            ]),
            ("Research and report three examples", [
                Check(words: "Find the Wikipedia article about the Galapagos Islands and show me wildlife.",
                      verify: section("en.wikipedia.org", "/wiki/gal", "wildlife")),
                Check(words: "Tell me three animals from that section.") {
                    _, events in
                    events.contains { $0.lowercased().contains("iguana") && $0.lowercased().contains("tortoise") }
                },
            ]),
        ]
        let arguments = CommandLine.arguments
        let selection = arguments.firstIndex(of: "--case").flatMap { arguments.dropFirst($0 + 1).first }
        let selectedCases = Set(selection?.split(separator: ",").compactMap { Int($0) } ?? [])
        var completed = 0
        for (index, workflow) in workflows.enumerated() {
            if !selectedCases.isEmpty && !selectedCases.contains(index + 1) { continue }
            let (name, checks) = workflow
            let start = ContinuousClock.now
            log("WORKFLOW \(index + 1) \(name)")
            var passed = 0
            var firstResult: String?
            for (step, check) in checks.enumerated() {
                let marker = ui.events.first
                log("  COMMAND \(check.words)")
                try await command(check.words)
                let address = browser.opened ? try browser.current() : "about:blank"
                let events = Array(ui.events.prefix { $0 != marker }.reversed())
                var ok = URL(string: address).map { check.verify($0, events) } ?? false
                if index == 2 {
                    if step == 0 && ok { firstResult = address }
                    if step == 3 { ok = ok && address != firstResult }
                }
                log("  \(ok ? "PASS" : "FAIL") \(step + 1)/\(checks.count) | \(ui.status) | \(address)")
                for event in events where !event.contains("Heard ·") { log("    \(event)") }
                if ok { passed += 1 }
                else if index == 4, step == 0,
                    URL(string: address)?.path.hasPrefix("/wiki/Wildlife_of_the_Gal") == true
                {
                    log("  Related article reached. Continuing to test the requested answer.")
                } else { break }
            }
            if passed == checks.count { completed += 1 }
            log("END \(index + 1) \(passed)/\(checks.count) commands · \(start.duration(to: .now))")
        }
        log("Completed workflows \(completed)")
    }
}
