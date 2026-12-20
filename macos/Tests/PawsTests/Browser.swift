import Foundation

@MainActor final class FixtureBrowser: Browsing {
    var opened = false
    var onMessage: (String) -> Void = { _ in }
    var location = "about:blank"
    var actions = [String]()
    var reads = 0
    var destinations = [String]()
    var simulateLoading = false
    var failScroll = false
    var wrapped = false
    var scenario: Scenario?
    func loading() -> Bool { simulateLoading }
    var repository = false
    var revealed: String?
    static let repo = "https://github.com/ggml-org/llama.cpp"
    func open() {
        opened = true
        actions.append("launch")
    }
    func current() -> String { location }
    func navigate(_ url: String, from expected: String) {
        precondition(location == expected)
        destinations.append(location)
        location = url
        actions.append(url)
    }
    func page(until deadline: ContinuousClock.Instant) async throws -> Page {
        let url = location
        reads += 1
        // Simulate a browser that returns a stale page even after cancellation.
        await Task.detached { try? await Task.sleep(for: .milliseconds(300)) }.value
        if scenario == .missions {
            if url == "https://www.nasa.gov/" {
                return Page.fixture(url, [Candidate(title: "Missions", url: "https://www.nasa.gov/missions/")])
            }
            return Page.fixture(url, [
                Candidate(title: "Website", url: "https://science.nasa.gov/wavelength/website/", heading: true, sourceHost: "science.nasa.gov"),
                Candidate(title: "NASA", url: "https://www.nasa.gov/", heading: true, sourceHost: "www.nasa.gov")
            ])
        }
        if scenario == .saturn {
            return Page.fixture(url, [
                Candidate(title: "Rings of Saturn (band)", url: "https://en.wikipedia.org/wiki/Rings_of_Saturn_(band)", heading: true),
                Candidate(title: "Rings of Saturn", url: "https://en.wikipedia.org/wiki/Rings_of_Saturn", heading: true)
            ])
        }
        if repository {
            let repo = Self.repo
            let paths = [
                repo: [
                    ("docs", "/tree/master/docs"), ("README", "/blob/master/README.md"),
                    ("Quick start", "#quick-start"), ("Releases", "/releases"),
                ],
                repo + "/tree/master/docs": [
                    ("build.md", "/blob/master/docs/build.md"), ("install.md", "/blob/master/docs/install.md"),
                    ("Docker", "/blob/master/docs/docker.md"),
                ],
            ]
            if url.hasSuffix("install.md") {
                return Page.fixture(url, [Candidate(title: "Homebrew (Mac and Linux)", url: nil, heading: true)])
            }
            if let links = paths[url] {
                return Page.fixture(url, links.map { Candidate(title: $0.0, url: repo + $0.1) })
            }
            return Page.fixture(
                url,
                [
                    Candidate(title: "An introduction to llama.cpp", url: "https://example.org/b", heading: true),
                    Candidate(title: "ggml-org/llama.cpp · LLM inference in C/C++", url: repo, heading: true),
                ])
        }
        let urls = ["https://example.org/a", "https://example.org/b"]
        if wrapped {
            return Page.fixture(url, [
                Candidate(title: "Cats", url: "https://www.google.com/goto?url=CAESk9nZZ947g-abc_Qy88", heading: true,
                          sourceHost: "example.org"),
                Candidate(title: "Other", url: urls[1], heading: true)
            ])
        }
        return Page.fixture(url, urls.map { Candidate(title: $0, url: $0, heading: true) })
    }
    func choose(_ item: Candidate, on page: Page) {
        if let url = item.url {
            navigate(Navigation.wrappedResult(url) ? "https://example.org/a" : url, from: page.url)
        } else { revealed = item.title }
    }
    func image() async -> Data? { nil }
    func scroll(_ direction: Int) throws {
        if failScroll { throw LiveError("The page didn’t move.") }
        actions.append("scroll \(direction)")
    }
    func back() {
        if let previous = destinations.popLast() { location = previous }
        actions.append("back")
    }
    func close() { opened = false }
}

@available(macOS 26, *)
@MainActor func scenarioReplays(_ brain: Brain) async throws {
    for task in Scenario.allCases {
        for pass in 0..<5 {
            let browser = FixtureBrowser(), ui = Live()
            browser.scenario = task
            browser.repository = task == .install
            browser.wrapped = task == .cats
            if task == .scroll { browser.open() }
            let session = LiveSession(ui, browser: browser, brain: brain, universal: false)
            // The same local model serves all thirty isolated controller instances.
            defer { session.pause() }
            for (n, line) in task.commands(pass).enumerated() {
                guard task.matches(Goal.parse(line), utterance: n) else {
                    throw LiveError("Unexpected parse for \(line) \(Goal.parse(line))")
                }
                session.receive(line, true)
                for _ in 0..<400 where session.working { try await Task.sleep(for: .milliseconds(50)) }
                if task == .pause && n == 0 { precondition(ui.paused && browser.actions.isEmpty) }
            }
            let ok: Bool
            switch task {
            case .install: ok = browser.revealed == "Homebrew (Mac and Linux)"
            case .saturn: ok = browser.location == "https://en.wikipedia.org/wiki/Rings_of_Saturn"
            case .missions: ok = browser.location == "https://www.nasa.gov/missions/"
            case .cats:
                ok = browser.actions == ["launch", Navigation.searchURL("cats"), "https://example.org/a", "back"]
            case .scroll: ok = browser.actions == ["launch", "scroll -1", "scroll 1"]
            case .pause: ok = browser.actions == ["launch", Navigation.searchURL("whales")] && !ui.paused
            }
            guard ok, ui.status == "Listening" else {
                throw LiveError("Fixture failed \(task) pass \(pass+1) \(ui.events.reversed().joined(separator: "\n"))")
            }
        }
        print("Passed \(task.rawValue) 5/5 on simulated pages")
    }
}

@available(macOS 26, *)
@MainActor func controlReplay() async throws {
    for partial in [false, true] {
        let browser = FixtureBrowser(), ui = Live()
        let session = LiveSession(ui, browser: browser, universal: false)
        defer { session.stop() }
        if partial { session.receive("Search for whale", false) }
        session.receive("Search for whales wait", true)
        try await Task.sleep(for: .milliseconds(720))
        precondition(ui.paused && !browser.actions.contains(where: { $0.contains("search?") }))
        session.receive("Continue", true)
        try await Task.sleep(for: .milliseconds(800))
        precondition(browser.actions == ["launch", Navigation.searchURL("whales")])
        session.receive("Scroll", false)
        try await Task.sleep(for: .milliseconds(70))
        session.receive("Scroll up", true)
        try await Task.sleep(for: .milliseconds(430))
        precondition(browser.actions.suffix(2) == [Navigation.searchURL("whales"), "scroll 1"])
        browser.failScroll = true
        session.receive("Scroll down", true)
        try await Task.sleep(for: .milliseconds(440))
        precondition(ui.status == "The page didn’t move.")
    }
    let browser = FixtureBrowser(), ui = Live()
    let session = LiveSession(ui, browser: browser, universal: false)
    defer { session.stop() }
    browser.wrapped = true
    browser.simulateLoading = true
    session.receive("Search for cats and open the first result and go back", true)
    try await Task.sleep(for: .milliseconds(300))
    precondition(browser.reads == 0 && browser.actions.count == 2)
    session.pause()
    browser.simulateLoading = false
    session.resume()
    try await Task.sleep(for: .milliseconds(820))
    precondition(browser.actions == ["launch", Navigation.searchURL("cats"), "https://example.org/a", "back"])
    precondition(browser.location == Navigation.searchURL("cats") && ui.status == "Listening")
    print("Passed interrupted searches, directional scroll, failed movement, wrapped result, verified back and delayed navigation")
}

@available(macOS 26, *)
@MainActor func slowPageReplay() async throws {
    let browser = FixtureBrowser()
    let ui = Live()
    let session = LiveSession(ui, browser: browser, universal: false)
    defer { session.stop() }
    session.receive("Open Chrome", false)
    precondition(browser.actions == ["launch"])
    session.receive("Open Chrome and search for flights to Paris", false)
    try await Task.sleep(for: .milliseconds(100))
    precondition(browser.actions == ["launch"])
    session.receive("Open Chrome and search for flights to Paris actually", false)
    session.receive("Open Chrome and search for flights to Paris actually Rome and open the second result", false)
    for _ in 0..<100 where browser.reads == 0 { try await Task.sleep(for: .milliseconds(30)) }
    let rome = Navigation.searchURL("flights to rome")
    precondition(browser.actions == ["launch", rome] && browser.reads > 0)
    session.receive(
        "Open Chrome and search for flights to Paris actually Rome and open the second result wait", false)
    precondition(ui.paused)
    session.receive(
        "Open Chrome and search for flights to Paris actually Rome and open the second result wait the first one instead",
        false)
    try await Task.sleep(for: .milliseconds(1000))
    precondition(browser.actions == ["launch", rome, "https://example.org/a"])
    session.receive(
        "Open Chrome and search for flights to Paris actually Rome and open the second result wait the first one instead",
        true)
    session.receive("Search for test", false)
    try await Task.sleep(for: .milliseconds(70))
    session.pause()
    try await Task.sleep(for: .milliseconds(770))
    precondition(browser.actions.count == 3)
    session.resume()
    try await Task.sleep(for: .milliseconds(200))
    precondition(browser.actions.last == Navigation.searchURL("test"))
    print("Passed delayed page, voice redirect, manual pause and explicit resume")
}

@available(macOS 26, *)
@MainActor func stalePageReplay() async throws {
    for endSession in [false, true] {
        let browser = FixtureBrowser()
        let ui = Live()
        let session = LiveSession(ui, browser: browser, universal: false)
        session.receive("Search for a red panda and open the first result", true)
        for _ in 0..<100 where browser.reads == 0 { try await Task.sleep(for: .milliseconds(30)) }
        precondition(browser.reads == 1)
        if endSession {
            session.stop()
        } else {
            browser.location = "https://example.org/other"
        }
        try await Task.sleep(for: .milliseconds(450))
        precondition(browser.actions == ["launch", Navigation.searchURL("a red panda")])
        if !endSession { session.stop() }
    }
    print("Passed changed-page and stopped-session checks with a late browser response")
}
