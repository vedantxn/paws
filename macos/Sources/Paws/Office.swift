import AppKit
import ApplicationServices
import Carbon

@MainActor final class OfficeControl {
    let surface: DesktopSurface
    private var gridWindow: AXUIElement?
    private var gridTable: AXUIElement?
    private var gridApp: DesktopApp?
    private var reportWindow: AXUIElement?
    init(_ surface: DesktopSurface) { self.surface = surface }

    func newBlank(in app: DesktopApp, kind: String) async throws {
        let original = try surface.validate()
        guard original.app == app else { throw LiveError("Bring the requested office app forward.") }
        let former = (axValue(AXUIElementCreateApplication(original.pid), "AXWindows") as? [AXUIElement]) ?? [original.ax]
        let receipt = surface.beginTransition()
        defer { surface.endTransition(receipt) }
        let before = try await surface.inspect(original)
        if !before.nodes.contains(where: { $0.label.cleaned == "choose a template" }) {
            _ = try surface.validate()
            surface.onDispatch()
            try DesktopAX.key(UInt16(kVK_ANSI_N), flags: .maskCommand, pid: original.pid)
        }
        var chooser: DesktopWindow?
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(150))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid else {
                throw LiveError("The office app lost focus while creating the document.")
            }
            guard let next = try? surface.focusedWindow(in: original, transition: receipt) else { continue }
            let snapshot = try await surface.inspect(next)
            if snapshot.nodes.contains(where: { $0.label.cleaned == "choose a template" }) {
                chooser = next
                break
            }
        }
        guard let chooser else { throw LiveError("I couldn't locate the blank-template chooser.") }
        let picker = try await surface.inspect(chooser)
        let blanks = picker.nodes.filter { $0.enabled && $0.named("Blank") && ["AXButton", "AXCell", "AXImage", "AXRow", "AXRadioButton"].contains($0.role) }
        if let blank = blanks.first {
            _ = try surface.focusedWindow(in: original, transition: receipt)
            surface.onDispatch()
            if (try? DesktopAX.press(blank.ax)) == nil,
                AXUIElementSetAttributeValue(blank.ax, "AXSelected" as CFString, kCFBooleanTrue) != .success {
                try DesktopAX.click(DesktopAX.frame(blank.ax), in: DesktopAX.frame(chooser.ax), pid: chooser.pid, expected: blank.ax)
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        let refreshedPicker = try await surface.inspect(chooser)
        guard let create = refreshedPicker.nodes.first(where: { $0.role == "AXButton" && $0.label.cleaned == "create" && $0.enabled }) else {
            throw LiveError("The Create control is unavailable.")
        }
        // Blank is normally the default. Verify the outcome is an empty grid
        // or empty page before allowing any data entry.
        surface.onDispatch()
        try? DesktopAX.press(create.ax)
        for attempt in 0..<50 {
            try await Task.sleep(for: .milliseconds(150))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid else {
                throw LiveError("The office app lost focus before the new document was verified.")
            }
            guard let next = try? surface.focusedWindow(in: original, transition: receipt) else { continue }
            if CFEqual(next.ax, chooser.ax) {
                if attempt == 5 {
                    let refreshed = try await surface.inspect(next)
                    if let button = refreshed.nodes.first(where: { $0.role == "AXButton" && $0.label.cleaned == "create" }) {
                        try? DesktopAX.click(DesktopAX.frame(button.ax), in: DesktopAX.frame(next.ax), pid: next.pid, expected: button.ax)
                    }
                }
                continue
            }
            guard !former.contains(where: { CFEqual($0, next.ax) }) else { continue }
            if surface.target.map({ CFEqual($0.ax, original.ax) }) == true {
                // Creation has reached a distinct new window. Bind it before
                // examining data, but do not authorize worksheet entry until
                // the blank table itself has been independently verified.
                try surface.adopt(next, transition: receipt)
            }
            let state = try await surface.inspect(next)
            #if LIVE_TRIAL
            if CommandLine.arguments.contains("--worksheet-fixture"), attempt.isMultiple(of: 5) {
                let tables = state.nodes.filter { $0.role == "AXTable" }
                let shapes = tables.compactMap { try? grid($0.ax) }.map { rows in
                    "\(rows.count)x\(rows.first?.count ?? 0), nonempty=\(rows.flatMap { $0 }.filter { !value($0).isEmpty }.count)"
                }
                let roles = Dictionary(grouping: state.nodes, by: \.role).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: " ")
                Integration.log("WORKSHEET candidate \(axValue(next.ax, "AXTitle") as? String ?? "untitled") · tables \(tables.count) · \(shapes.joined(separator: ", ")) · \(roles)")
                if tables.isEmpty, attempt == 0 {
                    for node in state.nodes where ["AXUnknown", "AXScrollArea", "AXLayoutArea", "AXGroup"].contains(node.role) {
                        var attributeNames: CFArray?
                        _ = AXUIElementCopyAttributeNames(node.ax, &attributeNames)
                        Integration.log("WORKSHEET canvas \(node.role) \(node.label.prefix(100)) \(DesktopAX.frame(node.ax)) · attributes \((attributeNames as? [String] ?? []).joined(separator: ","))")
                    }
                }
            }
            #endif
            if kind == "grid", let table = state.nodes.first(where: { $0.role == "AXTable" }),
                let cells = try? grid(table.ax), !cells.isEmpty, cells.flatMap({ $0 }).allSatisfy({ value($0).isEmpty }) {
                try surface.adopt(next, transition: receipt)
                try surface.recordCreatedDocument(next)
                gridWindow = next.ax
                gridTable = table.ax
                gridApp = app
                return
            }
            if kind == "report", let editor = pageEditor(state), editor.value.isEmpty {
                try surface.adopt(next, transition: receipt)
                try surface.recordCreatedDocument(next)
                reportWindow = next.ax
                return
            }
        }
        throw LiveError("I couldn't verify a new blank \(kind).")
    }

    private func value(_ cell: AXUIElement) -> String {
        if let text = axValue(cell, "AXValue") as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = axValue(cell, "AXValue") as? NSNumber { return number.stringValue }
        let text = ["AXTitle", "AXDescription", "AXLabel"].compactMap { axValue(cell, $0) as? String }.first { !$0.isEmpty } ?? ""
        return text.sub(#"(?i)(?:,?\s*(?:column header cell|row header cell|is editing))+$"#).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func grid(_ table: AXUIElement) throws -> [[AXUIElement]] {
        let rows = (axValue(table, "AXRows") as? [AXUIElement]) ??
            (axValue(table, "AXChildren") as? [AXUIElement] ?? []).filter { axValue($0, "AXRole") as? String == "AXRow" }
        let result = rows.prefix(100).map { row in
            (axValue(row, "AXChildren") as? [AXUIElement] ?? []).filter { axValue($0, "AXRole") as? String == "AXCell" }
        }
        guard !result.isEmpty, result.allSatisfy({ !$0.isEmpty }) else { throw LiveError("No accessible worksheet cells.") }
        return result
    }

    private func cells() async throws -> (DesktopWindow, [[AXUIElement]]) {
        let state = try await surface.snapshot()
        guard let gridWindow, CFEqual(state.target.ax, gridWindow),
            let table = state.nodes.first(where: { node in
                node.role == "AXTable" && (gridTable.map { CFEqual($0, node.ax) } ?? true)
            }) else {
            throw LiveError("Return to the worksheet Paws created.")
        }
        if let gridTable, !CFEqual(gridTable, table.ax) {
            throw LiveError("The selected worksheet table changed.")
        }
        return (state.target, try grid(table.ax))
    }

    nonisolated static func isSpreadsheet(_ app: String) -> Bool {
        ["numbers", "microsoft excel", "excel"].contains(app.cleaned)
    }

    private func visibleGrid(_ state: DesktopSnapshot) -> (AXUIElement, [[AXUIElement]])? {
        guard Self.isSpreadsheet(state.target.app.name) else { return nil }
        let tables = state.nodes.filter { $0.role == "AXTable" }.compactMap { node -> (AXUIElement, [[AXUIElement]])? in
            guard let rows = try? grid(node.ax) else { return nil }
            return (node.ax, rows)
        }
        return tables.count == 1 ? tables.first : nil
    }

    func worksheetDescription(_ state: DesktopSnapshot) -> String? {
        guard let (_, rows) = visibleGrid(state), let columns = rows.first?.count else { return nil }
        var values: [String] = []
        var observed: [String: String] = [:]
        for (r, row) in rows.prefix(30).enumerated() {
            for (c, cell) in row.prefix(20).enumerated() {
                let text = value(cell)
                if !text.isEmpty, let letter = UnicodeScalar(65+c) {
                    let address = "\(Character(letter))\(r+1)"
                    observed[address] = text
                    values.append("\(address): \(text)")
                }
            }
        }
        let facts = Self.worksheetFacts(observed)
        return "Accessible worksheet: \(rows.count) rows, \(columns) columns.\n"
            + (facts.isEmpty ? "" : facts + "\n")
            + "Observed nonempty cells in first 30 rows and 20 columns:\n" + values.prefix(80).joined(separator: "\n")
    }

    /// Compute reusable numeric facts from actual observed worksheet cells.
    /// Coordinates and row labels remain attached to every statistic.
    nonisolated static func worksheetFacts(_ cells: [String: String]) -> String {
        struct Entry {
            let address: String
            let row: Int
            let number: Double
        }
        var columns: [Int: [Entry]] = [:]
        for (address, text) in cells {
            guard let position = Self.address(address),
                let number = Double(text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)),
                number.isFinite else { continue }
            columns[position.column, default: []].append(Entry(address: address, row: position.row, number: number))
        }
        func formatted(_ value: Double) -> String {
            String(format: "%.12g", value)
        }
        func label(_ entry: Entry) -> String {
            let rowLabel = cells["A\(entry.row + 1)"] ?? ""
            return rowLabel.isEmpty || Double(rowLabel) != nil ? entry.address : "\(entry.address) [\(rowLabel)]"
        }
        var facts: [String] = []
        for (_, values) in columns.sorted(by: { $0.key < $1.key }) where values.count >= 2 {
            let sorted = values.sorted { $0.number == $1.number ? $0.row < $1.row : $0.number < $1.number }
            let sum = sorted.reduce(0.0) { $0 + $1.number }
            guard sum.isFinite, let minimum = sorted.first, let maximum = sorted.last else { continue }
            let mean = sum / Double(sorted.count)
            let middle = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1].number + sorted[middle].number) / 2 : sorted[middle].number
            let column = minimum.address.prefix(while: \.isLetter)
            let above = sorted.filter { $0.number > mean }.map(label).joined(separator: ", ")
            facts.append("Column \(column): count=\(sorted.count), sum=\(formatted(sum)), mean=\(formatted(mean)), median=\(formatted(median)), minimum=\(formatted(minimum.number)) at \(label(minimum)), maximum=\(formatted(maximum.number)) at \(label(maximum)), above mean: \(above.isEmpty ? "none" : above).")
        }
        return facts.isEmpty ? "" : "Computed from observed numeric cells only:\n" + facts.joined(separator: "\n")
    }

    func bindGrid(in state: DesktopSnapshot, allowExisting: Bool) throws {
        let current = try surface.validate()
        guard CFEqual(current.ax, state.target.ax), current.pid == state.target.pid,
            let (table, _) = visibleGrid(state) else { throw LiveError("A unique accessible worksheet is required.") }
        let alreadyBound = gridWindow.map { CFEqual($0, current.ax) } == true
            && gridTable.map { CFEqual($0, table) } == true
        guard allowExisting || alreadyBound else { throw LiveError("Create a blank worksheet or identify the existing worksheet to edit.") }
        gridWindow = current.ax
        gridTable = table
        gridApp = current.app
    }

    func reopenGrid(in app: DesktopApp) async throws {
        try await surface.open(app, restoring: gridApp == app ? gridWindow : nil)
    }

    nonisolated static func address(_ raw: String) -> (row: Int, column: Int)? {
        let text = raw.uppercased().replacingOccurrences(of: " ", with: "")
        let letters = text.prefix { $0.isLetter }
        guard (1...2).contains(letters.count), let row = Int(text.dropFirst(letters.count)), row > 0 else { return nil }
        var col = 0
        for letter in letters {
            guard let ascii = letter.asciiValue, (65...90).contains(ascii) else { return nil }
            col = col * 26 + Int(ascii - 64)
        }
        return (row - 1, col - 1)
    }

    func set(_ address: String, text: String, bulk: Bool = false) async throws {
        let (window, contents) = try await cells()
        guard let position = Self.address(address), contents.indices.contains(position.row),
            contents[position.row].indices.contains(position.column), !text.isEmpty else {
            throw LiveError("The worksheet cell is unavailable.")
        }
        let target = contents[position.row][position.column]
        let matrix = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }
        guard position.row + matrix.count <= contents.count,
            matrix.enumerated().allSatisfy({ position.column + $0.element.count <= contents[position.row + $0.offset].count }) else {
            throw LiveError("The data would extend past the existing table.")
        }
        if !bulk && (matrix.count > 1 || matrix.first?.count ?? 0 > 1) {
            for (r, row) in matrix.enumerated() {
                for (c, item) in row.enumerated() where !item.isEmpty {
                    try Task.checkCancellation()
                    let col = position.column + c
                    guard col < 26, let letter = UnicodeScalar(65 + col) else { throw LiveError("The column is outside the supported visible grid.") }
                    try await set(String(Character(letter)) + String(position.row + r + 1), text: item)
                }
            }
            return
        }
        if matrix.count == 1, matrix.first?.count == 1, value(target) == text { return }
        _ = try surface.validate()
        // AXPress targets the edit control. Escape exits editing while keeping
        // that cell selected, so a tab-separated paste fills the grid.
        try? DesktopAX.press(target)
        try await Task.sleep(for: .milliseconds(100))
        try DesktopAX.key(UInt16(kVK_Escape), pid: window.pid)
        try await Task.sleep(for: .milliseconds(100))
        if axValue(target, "AXSelected") as? Bool != true {
            try DesktopAX.click(DesktopAX.frame(target), in: DesktopAX.frame(window.ax), pid: window.pid, expected: target)
            try await Task.sleep(for: .milliseconds(100))
            try DesktopAX.key(UInt16(kVK_Escape), pid: window.pid)
        }
        guard axValue(target, "AXSelected") as? Bool == true else { throw LiveError("I couldn't confirm the selected cell.") }
        _ = try surface.validate()
        let clipboard = NSPasteboard.general
        let saved = (clipboard.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for type in old.types { if let data = old.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
        let change = clipboard.changeCount
        defer {
            if clipboard.changeCount == change {
                clipboard.clearContents()
                if !saved.isEmpty { clipboard.writeObjects(saved) }
            }
        }
        try Task.checkCancellation()
        surface.onDispatch()
        try DesktopAX.key(UInt16(kVK_ANSI_V), flags: .maskCommand, pid: window.pid)
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(120))
            let (_, updated) = try await cells()
            if matrix.enumerated().allSatisfy({ r, row in
                row.enumerated().allSatisfy { c, expected in
                    let actual = value(updated[position.row + r][position.column + c])
                    if let n = Double(expected.replacingOccurrences(of: ",", with: "")),
                        let m = Double(actual.replacingOccurrences(of: ",", with: "")) { return n == m }
                    return actual == expected.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }) { return }
        }
        throw LiveError("The worksheet did not confirm the requested cells.")
    }

    func read() async throws -> String {
        let (_, table) = try await cells()
        return table.map { $0.map(value).joined(separator: "\t") }.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.joined(separator: "\n")
    }

    #if LIVE_TRIAL
    func adoptResearchTestGrid() async throws -> String {
        let state = try await surface.snapshot()
        guard state.target.app.bundle == "com.apple.iWork.Numbers",
            let table = state.nodes.first(where: { $0.role == "AXTable" }) else { throw LiveError("Open the research worksheet.") }
        let rows = try grid(table.ax).map { $0.map(value) }
        guard rows.count >= 3, rows[1].count >= 2, rows[2].count >= 2,
            rows[1][0].cleaned == "mars", rows[2][0].cleaned == "jupiter",
            rows[1][1].replacingOccurrences(of: ",", with: "") == "687",
            rows[2][1].replacingOccurrences(of: ",", with: "") == "4333" else { throw LiveError("The worksheet is not the verified research test.") }
        gridWindow = state.target.ax
        gridTable = table.ax
        gridApp = state.target.app
        return try await read()
    }
    #endif

    nonisolated static func numericFacts(_ worksheet: String) -> String {
        let rows = worksheet.split(separator: "\n").compactMap { row -> (String, Double)? in
            let cells = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard cells.count >= 2, !cells[0].isEmpty,
                let number = Double(cells[1].replacingOccurrences(of: ",", with: "")), number.isFinite else { return nil }
            return (String(cells[0]), number)
        }
        guard let minimum = rows.min(by: { $0.1 < $1.1 }), let maximum = rows.max(by: { $0.1 < $1.1 }),
            rows.count >= 2 else { return "" }
        var facts = "Verified numeric comparison: \(minimum.0) = \(minimum.1); \(maximum.0) = \(maximum.1). Difference = \(maximum.1 - minimum.1)."
        if minimum.1 != 0 { facts += " Ratio = " + String(format: "%.3f", maximum.1 / minimum.1) + "." }
        if rows.count > 2 {
            let sorted = rows.sorted { $0.1 < $1.1 }
            let sum = rows.reduce(0.0) { $0 + $1.1 }
            let mean = sum / Double(rows.count)
            let middle = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1].1 + sorted[middle].1) / 2 : sorted[middle].1
            let above = sorted.filter { $0.1 > mean }.map(\.0).joined(separator: ", ")
            facts += " Count = \(rows.count); total = \(sum); mean = \(mean); median = \(median). Above the mean: \(above.isEmpty ? "none" : above)."
            facts += " Ascending order: " + sorted.map { "\($0.0) = \($0.1)" }.joined(separator: ", ") + "."
        }
        return facts
    }

    private func pageEditor(_ state: DesktopSnapshot) -> DesktopNode? {
        state.nodes.first { $0.role == "AXTextArea" && $0.editable && [$0.description.cleaned, $0.title.cleaned].contains("body") }
    }

    func writeReport(_ text: String) async throws {
        let state = try await surface.snapshot()
        guard let reportWindow, CFEqual(reportWindow, state.target.ax), let editor = pageEditor(state), editor.value.isEmpty else {
            throw LiveError("I couldn't verify the blank report editor.")
        }
        try await surface.paste(text, in: editor)
        let after = try await surface.snapshot()
        let actual = after.nodes.filter { $0.role == "AXTextArea" && [$0.description.cleaned, $0.title.cleaned].contains("body") }.map(\.value).joined(separator: "\n")
        let normalized: (String) -> String = { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        guard normalized(actual) == normalized(text) else {
            throw LiveError("Pages did not confirm the report text.")
        }
    }
}
