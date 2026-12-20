import Foundation

struct LiveError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    var cleaned: String {
        lowercased().replacingOccurrences(of: "[,!?;:]+|[.](?=\\s|$)", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
    func sub(_ pattern: String, _ replacement: String = "") -> String {
        replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

// Each partial replaces the provisional tail. A new finalized segment never appends
// its preceding guesses. Segment boundaries need not match command boundaries.
struct SpeechBuffer {
    var history = ""
    var partial = ""
    private var through = -Double.infinity
    private var latest = -Double.infinity
    var text: String { [history, partial].filter { !$0.isEmpty }.joined(separator: " ") }
    @discardableResult
    mutating func update(_ value: String, final: Bool, range: Range<Double>? = nil) -> Bool {
        if let range {
            // Late partials cannot replace a committed segment. A shorter final
            // may split a long partial into several consecutive final segments.
            guard range.upperBound > through + 0.001 else { return false }
            if !final, range.upperBound < latest - 0.01 { return false }
            latest = range.upperBound
            if final { through = range.upperBound }
        }
        partial = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if final {
            history = String(text.suffix(3000))
            partial = ""
        }
        return true
    }
}

enum Move: Equatable {
    case launch
    case search(String)
    case result(Int)
    case follow(String)
    case reveal(String)
    case back
    case scroll(Int)
}
struct Goal: Equatable {
    var steps: [Move] = []
    var query: String? {
        for case .search(let q) in steps { return q }
        return nil
    }
    var held = false
    var pause = false
    var stop = false
    var resume = false
    var corrected = false
    var unsupported = false
    var hasBoundary = false
    var incomplete = false
    static let ordinal = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
    ]
    static func rank(_ s: String) -> Int? {
        let value = s.sub("^(?:(?:open|click|choose|select|go to|show me) )?(?:on )?(?:the )?(?:result )?", "")
            .sub(" (?:search result|result|link|one|option)s?(?: instead)?$| instead$", "")
        if let i = ordinal.firstIndex(of: value) { return i + 1 }
        if let i = Int(value.sub("(st|nd|rd|th)$")), (1...10).contains(i) { return i }
        return nil
    }

    static func parse(_ input: String, previous: Goal = Goal()) -> Goal {
        var g = Goal()
        var s = input.cleaned.sub("^(?:hey paws |paws )?(?:please |can you |could you )?", "")
        s = s.sub(#"\b(?:read me|redmi|redme)\b"#, "readme")
            .sub(#"\b(?:git hub|gate hub)\b"#, "github")
            .sub(#"\bllama (?:dot )?c ?p ?p\b"#, "llama.cpp")
            .sub(#"\b(?:n a s a|nasa's)\b"#, "nasa")
            .sub(#"\b(?:dot |\.\s*)c ?p ?p\b"#, ".cpp").sub(" [.]", ".")
        if s.matches(#"\bstop(?: now| paws| listening)?$"#) {
            g.stop = true
            return g
        }
        if s.matches(#"\b(?:github|repo|repository)\b"#) {
            s = s.sub(#"\bllama\.cp\b"#, "llama.cpp")
        }
        let pauseSuffix = #"(?:\b(?:wait|pause|hold on|cancel|never mind)(?: please)?\s*)+$"#
        if s.matches(pauseSuffix) {
            let prefix = s.sub(pauseSuffix).sub(" (?:and|then)$")
            if !prefix.isEmpty { g = parse(prefix, previous: previous) }
            g.pause = true
            return g
        }
        if ["continue", "resume", "keep going"].contains(s) {
            g.resume = true
            return g
        }
        if s.matches(
            #"\b(?:purchase|buy|pay|send|delete|download|submit|sign in|log in|checkout|post a|book a|run the|execute)\b"#
        ) {
            g.unsupported = true
            return g
        }
        let clauses = s.sub(" instead$").sub(
            #"\b(?:and then |and |then )?(actually|instead|wait|i mean|scratch that|no make it)\b"#, "|!"
        )
        .sub(
            #"(?<!!)\s+(?:and then |and |then )?(?=(?:open|select|click|go to|go back|scroll|show me|search for|look up|look for|find)\b)"#,
            "|"
        )
        .components(separatedBy: "|")
        for raw in clauses {
            let correction = raw.hasPrefix("!") || (s.hasSuffix(" instead") && raw == clauses.last)
            let part = raw.sub("^! *", "").sub(" (?:and|then|and then)$", "")
            if correction {
                g.corrected = true
                if g.steps.isEmpty { g.steps = previous.steps }
                if part.isEmpty || ["the", "make it", "open", "open the", "show", "show me"].contains(part) {
                    g.held = true
                    continue
                }
                g.held = false
            }
            if part.isEmpty { continue }
            if part.matches("^(?:open|launch|start) (?:google )?chrome(?: and.*)?$") {
                g.steps = [.launch]
                continue
            }
            if part == "go back" || part == "back" {
                g.steps.append(.back)
                continue
            }
            if part.matches("^scroll(?: |$)") {
                if part.matches(#"\b(up|down)\b"#) {
                    g.steps.append(.scroll(part.matches(#"\bup\b"#) ? 1 : -1))
                } else { g.incomplete = true }
                continue
            }
            if let n = rank(part),
                correction || part.matches("open|click|select|choose|result|one|link|first|second|third|go to")
            {
                if correction {
                    g.steps.removeAll {
                        if case .result = $0 { return true }
                        return false
                    }
                }
                g.steps.append(.result(n))
                continue
            }
            if part.matches("^(?:search(?: for)?|google|look up|find|look for) ") {
                let q = part.sub("^(?:search(?: for)?|google|look up|find|look for) (?:the )?", "")
                if q.isEmpty || q.matches(#"(?:^| )(?:the|for|of|to|about|a|an|in|and|then|near|on|with|from|dot)$"#) {
                    g.incomplete = true
                    continue
                }
                g.steps = [.search(q)]
                if part.matches("^find |^look for ") { g.steps.append(.follow(q)) }
                continue
            }
            if part.matches("^(?:go to|show me|open|click|select|locate) ") {
                let target = part.sub("^(?:go to|show me|open|click|select|locate) (?:on )?(?:the )?", "")
                if ["the", "a", "on", ""].contains(target) { g.incomplete = true; continue }
                if correction, case .reveal = g.steps.last { g.steps.removeLast() }
                if target.contains("readme") || part.hasPrefix("show me") || part.hasPrefix("locate") {
                    g.steps.append(.reveal(target))
                } else {
                    g.steps.append(.follow(target))
                }
                continue
            }
            if correction, let q = g.query {
                let replacement = part.sub("^(?:make it |to )?", "").sub(" instead$", "")
                if replacement.isEmpty {
                    g.held = true
                    continue
                }
                let prefix = q.range(of: #"^.*\b(?:to|from|in|for|near|about) "#, options: .regularExpression)
                let edited = prefix.map { String(q[$0]) + replacement } ?? replacement
                g.steps = [.search(edited)]
                if previous.steps.contains(.follow(q)) || s.hasPrefix("find ") { g.steps.append(.follow(edited)) }
            }
        }
        g.hasBoundary =
            s.matches(#"\s(?:and |then )?(?:open|go to|show me|click|select|scroll) .+"#) && g.query != nil
        return g
    }
}

// Invalidate asynchronous decisions as soon as either the user or the surface changes.
struct Revision {
    private(set) var number = 0
    mutating func advance() { number += 1 }
    func accepts(_ ticket: Int, expected: String, actual: String) -> Bool {
        ticket == number && expected == actual
    }
}

struct Candidate: Sendable, Equatable {
    let title: String
    let url: String?
    var heading = false
    var visible = true
    var sourceHost: String?
    var snippet = ""
    var promoted = false
    var destination: String? {
        guard let url else { return nil }
        return Navigation.unwrapped(url) ?? url
    }
}
enum Navigation {
    static func google(_ host: String) -> Bool {
        ["www.google.com", "google.com", "www.google.co.in", "google.co.in"].contains(host.lowercased())
    }
    static func isSearch(_ url: String) -> Bool {
        guard let u = URL(string: url), let host = u.host else { return false }
        return google(host) && u.path == "/search" && allowed(url)
    }
    static func unwrapped(_ link: String) -> String? {
        guard let u = URLComponents(string: link), let host = u.host, google(host),
            ["/url", "/goto"].contains(u.path), allowed(link),
            let value = u.queryItems?.first(where: { ["q", "url"].contains($0.name) })?.value,
            allowed(value) else { return nil }
        return value
    }
    static func wrappedResult(_ link: String) -> Bool {
        guard let u = URLComponents(string: link), let host = u.host, google(host),
            u.path == "/goto", allowed(link),
            let value = u.queryItems?.first(where: { $0.name == "url" })?.value
        else { return false }
        return value.matches(#"^[A-Za-z0-9_-]{16,}={0,2}$"#)
    }
    static func sameSite(_ first: String, _ second: String) -> Bool {
        first.lowercased().sub("^www[.]") == second.lowercased().sub("^www[.]")
    }
    static func external(_ host: String) -> Bool {
        !host.lowercased().matches(#"(^|\.)(google|googleadservices|doubleclick|googlesyndication|googleusercontent)\."#)
    }
    static func allowed(_ string: String) -> Bool {
        guard let u = URL(string: string), u.scheme == "https", u.user == nil, u.password == nil,
            let host = u.host, host.contains("."), u.port == nil || u.port == 443,
            !host.matches(#"(^[\d.]+$|\.local$|\.localhost$|:)"#),
            let value = string.removingPercentEncoding?.lowercased()
        else { return false }
        return !value.matches(
            #"(?i)(?:^|[/?&=._-])(?:login|logout|signout|signin|checkout|cart|subscribe|unsubscribe|delete|purchase|download|oauth|authorize|payment|confirm|remove|buy|accounts)(?:[/?&=._-]|$)|\.(?:zip|dmg|pkg|exe|app|tar|gz|msi|deb|csv|docx?|xlsx?|pptx?|pdf)(?:[?#]|$)"#
        )
    }
    static func searchURL(_ query: String) -> String {
        "https://www.google.com/search?q="
            + (query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
            + "&udm=14"
    }
    static func formQuery(_ name: String, in url: URL) -> String? {
        // Search engines can canonicalize spaces as "+" instead of "%20".
        // Decode the form representation before comparing queries.
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems?
            .first(where: { $0.name == name })?.value?
            .replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
    static func namedQuery(_ target: String) -> String {
        let topic = namedTopic(target)
        guard !topic.isEmpty else { return target }
        if target.matches(#"\bwikipedia\b"#) { return "site:en.wikipedia.org " + topic }
        if target.matches(#"\bgithub\b"#) { return "site:github.com " + topic }
        if target.matches(#"\b(?:official|website|site)\b"#) { return topic + " official site" }
        return target
    }
    static func namedTopic(_ target: String) -> String {
        target.sub(#"\b(?:the|official|article|page|website|site|wikipedia|about|on|for|repo|repository|github)\b"#)
            .sub(#"['’]s\b"#).cleaned
    }
    static func organic(_ items: [Candidate]) -> [Candidate] {
        var seen = Set<String>()
        return items.filter { item in
            guard item.heading, !item.promoted, let url = item.destination, allowed(url), let host = URL(string: url)?.host,
                !item.title.cleaned.matches(#"\b(?:sponsored|advertisement|ad)\b"#)
            else { return false }
            if wrappedResult(url) {
                guard let site = item.sourceHost, external(site), allowed("https://" + site) else { return false }
                return seen.insert(site + "/" + item.title.cleaned).inserted
            }
            guard external(host) else { return false }
            return seen.insert(url).inserted
        }
    }
}

enum Ranking {
    static func namedResults(_ target: String, items: [Candidate]) -> [Candidate] {
        let results = Navigation.organic(items)
        let topic = Navigation.namedTopic(target)
        let words = topic.split(separator: " ").filter { $0.count > 2 }.map(String.init)
        return results.filter { item in
            let site = item.sourceHost ?? item.destination.flatMap { URL(string: $0)?.host } ?? ""
            let label = item.title.cleaned
            if target.matches(#"\bwikipedia\b"#) {
                guard site == "en.wikipedia.org" || site == "www.wikipedia.org" else { return false }
                if label.matches(#"^(category|file|talk|template|list of) "#) && !topic.hasPrefix("list") { return false }
                if let paren = label.lastIndex(of: "("), label.hasSuffix(")") {
                    let qualifier = label[paren...].dropFirst().dropLast()
                    if !qualifier.isEmpty && !topic.contains(qualifier) { return false }
                }
                return words.isEmpty || words.contains { label.contains($0) }
            }
            if target.matches(#"\bgithub\b"#) {
                guard Navigation.sameSite(site, "github.com") else { return false }
                return !label.matches(#"\bfork of\b| at [^ ]+\.[a-z]+$"#)
            }
            return true
        }
    }
    static func preferredResult(_ target: String, items: [Candidate]) -> Candidate? {
        let topic = Navigation.namedTopic(target)
        if topic.isEmpty { return nil }
        if target.contains("wikipedia") {
            let words = Set(topic.split(separator: " ").filter { $0.count > 2 })
            return items.first { !words.isEmpty && Set($0.title.cleaned.split(separator: " ").filter { $0.count > 2 }) == words }
        }
        if target.matches(#"\b(?:official|website|site)\b"#) {
            return items.first {
                guard let domain = $0.sourceHost?.sub("^www[.]"),
                    domain.split(separator: ".").first == Substring(topic) else { return false }
                return $0.title.cleaned == topic || $0.title.cleaned.hasPrefix(topic + " home")
            }
        }
        return nil
    }
    static func exact(_ target: String, _ item: Candidate) -> Bool {
        item.title.cleaned == target
            || (target.contains("mac") && target.contains("install") && item.url == nil
                && item.title.cleaned.contains("homebrew") && item.title.cleaned.contains("mac"))
    }
    // Prefer a specific installation guide or the documentation directory
    // of a source repository over a generic quick-start or a download.
    static func documentationStep(_ target: String, _ items: [Candidate]) -> Candidate? {
        guard target.contains("install") else { return nil }
        if let heading = items.first(where: { exact(target, $0) && $0.url == nil }) { return heading }
        if let file = items.first(where: {
            $0.title.cleaned.matches(#"^(?:install|installation)(?:\.md|\.rst|\.txt)$"#) && $0.url != nil
        }) {
            return file
        }
        return items.first {
            ["docs", "documentation"].contains($0.title.cleaned)
                && $0.url?.matches(#"/(?:tree/[^/]+/)?(?:docs|documentation)/?$"#) == true
        }
    }
    static func options(_ target: String, page: [Candidate], reveal: Bool, seen: Set<String>) -> [Candidate] {
        let words = Set(target.split(separator: " ").map(String.init)).subtracting([
            "the", "for", "of", "repo", "instructions", "to", "on", "a",
        ])
        let install = target.contains("install")
        let repo = words.contains("github") || target.contains("repo")
        var used = Set<String>()
        var scored: [(Candidate, Int, Int)] = []
        for (i, item) in page.enumerated() {
            let title = item.title.cleaned
            let url = (item.sourceHost.map { "https://" + $0 + "/" } ?? "") + (item.destination?.lowercased() ?? "")
            if !reveal && item.url == nil { continue }
            if let link = item.destination {
                guard Navigation.allowed(link), !seen.contains(link), !link.contains("google.com/search"),
                    !title.contains("sponsored")
                else { continue }
            }
            if title.isEmpty || !used.insert(item.url ?? title).inserted { continue }
            var score = words.reduce(0) { $0 + (title.contains($1) ? 6 : url.contains($1) ? 4 : 0) }
            if let source = item.sourceHost, words.contains(where: { source.split(separator: ".").contains(Substring($0)) }) { score += 20 }
            if exact(target, item) { score += 90 }
            if item.heading { score += 3 }
            if item.visible { score += 1 }
            if repo && url.hasPrefix("https://github.com/") { score += 8 }
            if install && reveal {
                if title == "docs" || title == "documentation" { score += 20 }
                if title.hasPrefix("install.") { score += 25 }
                if title.contains("homebrew") && title.contains("mac") && item.url == nil { score += 30 }
                if title.contains("brew install") && item.url == nil { score += 28 }
                if item.url == nil && !title.matches("brew install|homebrew|macos|mac ") { continue }
            }
            if item.url == nil && score <= 4 { continue }
            scored.append((item, score, i))
        }
        return scored.sorted { a, b in a.1 == b.1 ? a.2 < b.2 : a.1 > b.1 }.prefix(12).map { $0.0 }
    }
}

enum MailCommand: Equatable {
    case check
    case open(String)
    case draft(String)
    case revise(String)

    static func parse(_ text: String, editing: Bool) -> MailCommand? {
        let input = text.cleaned.sub(#"^(?:hey paws |paws )?(?:please |can you |could you )?"#)
        if input.matches(#"\b(?:send|submit|forward|delete|archive)\b"#) { return nil }
        if input.matches(#"^(?:check|open|show me|look at|read) (?:my |the )?(?:g\s?mail(?:s| inbox)?|inbox)(?: (?:in|on|and) safari)?$"#) {
            return .check
        }
        if input.matches(#"^open (?:the )?(?:g\s?mail |email )?(?:thread|message|conversation)(?: about| titled| with subject) "#) {
            let subject = input.sub(#"^open (?:the )?(?:g\s?mail |email )?(?:thread|message|conversation)(?: about| titled| with subject) "#)
            return subject.isEmpty ? nil : .open(subject)
        }
        let draft = #"^(?:draft|write|prepare) (?:me )?(?:an? |one |the )?(?:(?:short|brief|friendly|concise|polite) )*(?:reply|response)(?: to (?:this|the) (?:email|message|thread))?(?: (?:saying|that says|with) )?"#
        if let range = input.range(of: draft, options: .regularExpression),
            range.upperBound == input.endIndex || input[range.upperBound] == " " || input[range].hasSuffix(" ") {
            let rest = String(input[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            let style = ["short", "brief", "friendly", "concise", "polite"].filter { input[range].contains($0 + " ") }
            return .draft((style + [rest]).filter { !$0.isEmpty }.joined(separator: " "))
        }
        if editing && input.matches(#"^(?:actually |now )?(?:make (?:it|the (?:reply|draft)) |(?:revise|edit|rewrite|update|alter|change) (?:it|the (?:reply|draft))\b)"#) {
            return .revise(input)
        }
        return nil
    }
}
