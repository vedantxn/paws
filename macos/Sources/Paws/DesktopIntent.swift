import Foundation

enum DesktopArtifactKind: Equatable, Sendable {
    case summary, draft, text
}

enum DesktopInstruction: Equatable, Sendable {
    case open(DesktopApp)
    case chat(String)
    case read(String)
    case draft(String)
    case revise(String)
    case reviewSend
    case prepareEmail
    case newNote(String?)
    case copyNote(DesktopArtifactKind)
    case interpret(String)
    case localFile(DesktopApp, String)
    case newGrid(DesktopApp)
    case gridSet(String, String)
    case gridResult(String, String)
    case gridRead(String)
    case report(DesktopApp, String)
    case interface(DesktopApp, String)
}

struct DesktopGoal: Equatable, Sendable {
    var steps: [DesktopInstruction]
    var openingApp: DesktopApp? {
        steps.reversed().compactMap { step -> DesktopApp? in
            if case .open(let app) = step { return app }
            return nil
        }.first
    }

    static func parse(_ input: String, active: DesktopApp?, drafting: Bool, original: String? = nil) -> DesktopGoal? {
        var text = input.cleaned.sub(#"^(?:(?:hey )?paws |please |can you |could you )+"#)
        text = text.sub(#"^(?:and then|and|then) "#)
        text = text.sub(#"\b(?:what s app|what's app|whats app|what sap)\b"#, "whatsapp")
        text = text.sub(#"\b(?:text edit|text headed|text edited|text editor)\b"#, "textedit")
        text = text.sub(#"\bmyself chat\b"#, "my self chat")
        text = text.sub(#"\bsets (?=(?:cell|[a-z]{1,2} ?[0-9]))"#, "set ")
        if let active, ["com.apple.iWork.Numbers", "com.microsoft.Excel"].contains(active.bundle) {
            text = text.sub(#"\bsell (?=[a-z] ?[0-9])"#, "cell ")
            text = text.sub(#"\b(set|put|change) (?:cl|sl|l)([a-z][0-9]+)\b"#, "$1 cell $2")
        }
        text = text.sub(#"^(?:actually |instead |i mean |scratch that )(?=(?:open|find|look for|go to|search for)\b)"#)
        text = text.sub(#"\bcolumn see row "#, "column c row ")
        let spokenDigits = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        for (digit, word) in spokenDigits.enumerated() {
            text = text.sub(#"\b((?:cell|set|change|put|enter|at|in) [a-z]) "# + word + #"\b"#, "$1 " + String(digit))
            text = text.sub(#"\b(column [a-z] row) "# + word + #"\b"#, "$1 " + String(digit))
        }
        text = text.sub(#"\bcolumn ([a-z]{1,2}) row ([0-9]+)\b"#, "cell $1$2")
        if text.isEmpty { return nil }
        // Preserve the exact casing and spaces of a typed absolute document path.
        if let original, let active, original.lowercased().hasPrefix("open /") {
            return DesktopGoal(steps: [.localFile(active, String(original.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines))])
        }
        // Sending is a separate request. A draft instruction can never invoke it.
        if ["send it", "send this draft", "send the draft", "send this reply", "send the reply",
            "send this message", "send the message", "review and send it"].contains(text),
            active == .whatsapp {
            return DesktopGoal(steps: [.reviewSend])
        }
        if text.matches(#"^(?:send|forward|delete|archive|buy|pay|submit)\b"#) { return nil }

        var steps = [DesktopInstruction]()
        var app = active
        let clauses = text.sub(#"\b(?:actually|instead) (?=(?:open|find|search|read|summari[sz]e|draft|write|make|revise|put|copy|create|show|scroll|click|select|set|add|change|use|prepare)\b)"#, "|actually ").sub(#"\b(?:and then |and |then )(?=(?:open|find|search|read|summarize|summarise|draft|write|make|revise|put|copy|create|take|show|go back|scroll|click|select|set|add|change|calculate|compute|multiply|divide|add|subtract|press|enter|type|choose)\b)"#, "|")
            .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        for raw in clauses {
            var clause = raw
            if clause.hasPrefix("actually ") {
                clause = String(clause.dropFirst("actually ".count))
                if let last = steps.last {
                    if case .open = last {} else { steps.removeLast() }
                }
                app = steps.compactMap { step -> DesktopApp? in
                    if case .open(let target) = step { return target }
                    return nil
                }.last ?? active
            }
            if clause.matches(#"^(?:prepare to email|email|prepare an email with|draft an email with|use email for) (?:the |that )?report"#) {
                steps.append(.prepareEmail)
                continue
            }
            if let (target, remainder) = DesktopApp.matchOpening(clause) {
                steps.append(.open(target))
                app = target
                if remainder.isEmpty { continue }
                clause = remainder.sub(#"^(?:and then|and|then) "#)
            }
            if let app, ["com.apple.iWork.Numbers", "com.microsoft.Excel"].contains(app.bundle) {
                if clause.matches(#"^(?:create|open|start) (?:a )?(?:new )?(?:blank )?(?:spreadsheet|workbook|worksheet)"#) {
                    steps.append(.newGrid(app)); continue
                }
                if let match = clause.range(of: #"^(?:set|change|put|enter|write) (?:cell )?[a-z]{1,2} ?[0-9]+ (?:to|as|with) "#, options: .regularExpression) {
                    let prefix = String(clause[match])
                    let cell = prefix.sub(#"^(?:set|change|put|enter|write) (?:cell )?"#).sub(#" (?:to|as|with)$"#)
                    let payload = String(clause[match.upperBound...])
                    if !payload.isEmpty { steps.append(.gridSet(cell, payload)) }
                    continue
                }
                if let range = clause.range(of: #"(?:cell|at|in) [a-z]{1,2} ?[0-9]+$"#, options: .regularExpression),
                    clause.matches(#"^(?:add|put|copy|write|enter) "#) {
                    let cell = String(clause[range]).sub(#"^(?:cell|at|in) "#)
                    steps.append(.gridResult(cell, clause)); continue
                }
                if clause.matches(#"^(?:read|summari[sz]e|review|compare|analyse|analyze) (?:the |this )?(?:spreadsheet|worksheet|table|data)"#) {
                    steps.append(.gridRead(clause)); continue
                }
            }
            if let pages = DesktopApp.allCases.first(where: { $0.bundle == "com.apple.iWork.Pages" }),
                clause.matches(#"^(?:create|write|make|prepare) (?:a |the )?(?:new )?report (?:in|using) pages"#) {
                steps.append(.report(pages, clause)); app = pages; continue
            }
            if let app, app.bundle == "com.apple.Notes", clause.matches(#"^(?:create|open|start) (?:a )?new note"#) {
                steps.append(.interface(app, clause))
                continue
            }
            if clause.matches(#"^(?:create|open|start) (?:a )?new (?:local )?(?:note|textedit document)(?: |$)"#) {
                let content = (clauses.count == 1 ? original ?? clause : clause)
                    .sub(#"(?i)^(?:create|open|start) (?:a )?new (?:local )?(?:note|text\s?edit document)(?: (?:with|saying|that says) )?"#)
                steps.append(.newNote(content.isEmpty ? nil : content))
                app = .textedit
                continue
            }
            if clause.matches(#"^(?:put|copy|save|take|write) (?:that|this|the) (?:summary|reply|draft|text) (?:into|in|to) (?:a )?(?:new )?(?:note|textedit)"#) {
                let kind: DesktopArtifactKind = clause.matches(#"\b(?:draft|reply)\b"#) ? .draft :
                    clause.matches(#"\bsummary\b"#) ? .summary : .text
                steps.append(.copyNote(kind))
                app = .textedit
                continue
            }
            if app == .whatsapp {
                if clause.matches(#"^(?:open|find|look for|go to|search for)(?: (?:the|my))?(?: (?:whatsapp )?(?:chat|conversation)(?: with| for)?)? "#) {
                    let who = clause.sub(#"^(?:open|find|look for|go to|search for)(?: (?:the|my))?(?: (?:whatsapp )?(?:chat|conversation)(?: with| for)?)? "#)
                        .sub(#" (?:on|in) whatsapp$"#)
                    if !who.isEmpty && !["the", "my", "chat", "conversation", "chat with", "conversation with"].contains(who) {
                        if text.matches(#"\b(?:actually|instead) (?:open|find|look for|go to|search for)\b"#),
                            case .chat? = steps.last { steps.removeLast() }
                        steps.append(.chat(who))
                    }
                    continue
                }
                if clause.matches(#"^(?:read|summari[sz]e|tell me|what did|what are|what does|what was|what is)\b"#) {
                    steps.append(.read(clause)); continue
                }
                if clause.matches(#"^(?:draft|write|prepare) (?:me )?(?:a |one |the )?(?:(?:short|brief|friendly|concise|polite) )*(?:reply|response|message)\b"#) {
                    let request = clause.sub(#"^(?:draft|write|prepare) (?:me )?(?:a |one |the )?(?:(?:short|brief|friendly|concise|polite) )*(?:reply|response|message)(?: to (?:this|the) (?:chat|message|conversation))?(?: (?:saying|that says|with))?"#)
                    steps.append(.draft(request)); continue
                }
                if drafting || steps.contains(where: { if case .draft = $0 { true } else { false } }) {
                    if clause.matches(#"^(?:actually |now )?(?:make (?:it|the (?:draft|reply|message))\b|(?:revise|edit|rewrite|change|alter|update) (?:it|the (?:draft|reply|message))\b)"#) {
                        steps.append(.revise(clause))
                    }
                }
                continue
            }
            if let app, clause.matches(#"^(?:show|click|select|go back|scroll|find|search|read|summari[sz]e|open|type|calculate|compute|multiply|divide|add|subtract|press|enter|choose|tell|what|where|switch|turn|set|change|edit|make|navigate|create|go to|next|previous)\b"#) {
                let request = app == .safari && clauses.count == 1 && (original?.lowercased().hasPrefix("open https://") == true)
                    ? original ?? clause : clause
                steps.append(.interface(app, request))
            }
        }
        return steps.isEmpty ? nil : DesktopGoal(steps: steps)
    }
}

struct DeliveryReview: Equatable, Sendable, Identifiable {
    let id = UUID()
    let app: String
    let account: String
    let recipient: String
    let text: String
    let created = ContinuousClock.now
    var expired: Bool { ContinuousClock.now - created > .seconds(60) }
}
