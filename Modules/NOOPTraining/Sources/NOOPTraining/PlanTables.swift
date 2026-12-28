import Foundation

struct PlanProblem: LocalizedError, Sendable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
    static let limit = Self(
        "Use a file under 8 MB with at most 50 routines, 200 exercises per routine, 5,000 rows and 64 columns.")
    static let workbook = Self("Couldn’t read the workbook. Use plain values on visible sheets or save as CSV.")
    static let csv = Self("Check CSV quoting and export as UTF-8.")
}

struct PlanTable: Sendable {
    var title: String?
    var rows: [[String]] = []

    static func csv(_ data: Data) throws -> Self {
        guard var text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else { throw PlanProblem.csv }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var result = Self()
        enum Mode { case outside, quoted, closed }
        var mode = Mode.outside
        var row: [String] = []
        var cell = ""
        func finishCell() throws {
            guard row.count < 64, cell.utf8.count <= 16000, cell.count <= 4000 else { throw PlanProblem.limit }
            row.append(cell)
            cell = ""
            mode = .outside
        }
        func finishRow() throws {
            try finishCell()
            guard result.rows.count < 5000 else { throw PlanProblem.limit }
            result.rows.append(row)
            row.removeAll(keepingCapacity: true)
        }
        for c in text {
            if mode == .quoted {
                if c == "\"" { mode = .closed } else { cell.append(c) }
            } else if c == "\"" {
                if mode == .closed { cell.append(c) } else if !cell.isEmpty { throw PlanProblem.csv }
                mode = .quoted
            } else if c == "," {
                try finishCell()
            } else if c.isNewline {
                try Task.checkCancellation()
                try finishRow()
            } else if mode == .closed {
                throw PlanProblem.csv
            } else {
                cell.append(c)
            }
            guard cell.utf8.count <= 16000 else { throw PlanProblem.limit }
        }
        guard mode != .quoted else { throw PlanProblem.csv }
        if !row.isEmpty || !cell.isEmpty || mode == .closed { try finishRow() }
        return result
    }

    /// Parse only XML files selected by the host's bounded ZIP reader. Relationship names never become URLs.
    static func workbook(_ files: [String: Data]) throws -> [Self] {
        guard files.count <= 53, files.values.reduce(0, { $0 + $1.count }) <= 16 << 20,
            let book = files["xl/workbook.xml"], let relationships = files["xl/_rels/workbook.xml.rels"]
        else { throw PlanProblem.workbook }
        let sheets = try WorkbookXML.parse(book, .book).sheets
        let links = try WorkbookXML.parse(relationships, .links).links
        let strings = try files["xl/sharedStrings.xml"].map { try WorkbookXML.parse($0, .strings).strings } ?? []
        guard !sheets.isEmpty, sheets.count <= 50 else { throw PlanProblem.workbook }
        var result: [Self] = []
        var count = 0
        for (title, id) in sheets {
            guard let target = links[id], let file = files[target] else { throw PlanProblem.workbook }
            let sheet = try WorkbookXML.parse(file, .sheet, strings: strings)
            count += sheet.table.rows.count
            guard count <= 5000 else { throw PlanProblem.limit }
            result.append(Self(title: title, rows: sheet.table.rows))
        }
        return result
    }
}

private final class WorkbookXML: NSObject, XMLParserDelegate {
    enum Kind { case book, links, strings, sheet }
    private var kind = Kind.sheet
    private var depth = 0
    private var text = ""
    private var collecting = false
    private var style: String?
    private var row: [String]?
    private var characters = 0
    private var failure: Error?
    var sheets: [(String, String)] = []
    var links: [String: String] = [:]
    var strings: [String] = []
    var table = PlanTable()

    static func parse(_ data: Data, _ kind: Kind, strings: [String] = []) throws -> WorkbookXML {
        try Task.checkCancellation()
        guard !data.contains(0), let value = String(data: data, encoding: .utf8),
            value.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
            value.range(of: "<!ENTITY", options: .caseInsensitive) == nil
        else { throw PlanProblem.workbook }
        let reader = WorkbookXML()
        reader.kind = kind
        reader.strings = strings
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), reader.failure == nil else { throw reader.failure ?? PlanProblem.workbook }
        return reader
    }

    private func reject(_ parser: XMLParser, _ reason: Error = PlanProblem.workbook) {
        failure = reason
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes attrs: [String: String] = [:]
    ) {
        depth += 1
        guard depth < 64, !Task.isCancelled else {
            reject(parser)
            return
        }
        let name = String(elementName.split(separator: ":").last ?? "")
        switch (kind, name) {
        case (.book, "sheet"):
            guard (attrs["state"] ?? "visible") == "visible" else { return }
            guard let title = attrs["name"], let id = attrs["r:id"], title.count <= 120 else {
                reject(parser)
                return
            }
            sheets.append((title, id))
        case (.links, "Relationship"):
            guard attrs["Type"]?.hasSuffix("/worksheet") == true else { return }
            guard attrs["TargetMode"] != "External", let id = attrs["Id"], let target = attrs["Target"],
                links[id] == nil
            else {
                reject(parser)
                return
            }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            guard path.range(of: #"^xl/worksheets/sheet[0-9]+\.xml$"#, options: .regularExpression) != nil else {
                reject(parser)
                return
            }
            links[id] = path
        case (.strings, "si"):
            text = ""
        case (.sheet, "row"):
            guard row == nil, table.rows.count < 5000 else {
                reject(parser, PlanProblem.limit)
                return
            }
            row = []
        case (.sheet, "c"):
            guard let count = row?.count, style == nil else {
                reject(parser)
                return
            }
            if let ref = attrs["r"] {
                let letters = ref.utf8.prefix { (65...90).contains($0) }
                guard (1...2).contains(letters.count) else {
                    reject(parser, PlanProblem.limit)
                    return
                }
                let column = letters.reduce(0) { $0 * 26 + Int($1) - 64 } - 1
                guard column >= count, column < 64 else {
                    reject(parser, PlanProblem.limit)
                    return
                }
                row?.append(contentsOf: repeatElement("", count: column - count))
            }
            text = ""
            style = attrs["t"] ?? "n"
        case (.sheet, "f"):
            reject(parser, PlanProblem("Replace formulas with their values before importing."))
        case (.sheet, "v"), (.strings, "t"), (.sheet, "t"): collecting = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard collecting else { return }
        guard text.utf8.count + string.utf8.count <= 16000 else {
            reject(parser, PlanProblem.limit)
            return
        }
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let value = String(data: CDATABlock, encoding: .utf8) else {
            reject(parser)
            return
        }
        self.parser(parser, foundCharacters: value)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        let name = String(elementName.split(separator: ":").last ?? "")
        switch (kind, name) {
        case (.sheet, "v"), (.strings, "t"), (.sheet, "t"): collecting = false
        case (.strings, "si"):
            guard strings.count < 100_000, text.count <= 4000 else {
                reject(parser, PlanProblem.limit)
                return
            }
            strings.append(text)
        case (.sheet, "c"):
            guard let style, let width = row?.count, width < 64 else {
                reject(parser, PlanProblem.limit)
                return
            }
            if style == "s" {
                guard let i = Int(text), strings.indices.contains(i) else {
                    reject(parser)
                    return
                }
                text = strings[i]
            } else if !["n", "str", "inlineStr"].contains(style) {
                reject(parser)
                return
            }
            characters += text.utf8.count
            guard text.count <= 4000, characters <= 16 << 20 else {
                reject(parser, PlanProblem.limit)
                return
            }
            row?.append(text)
            self.style = nil
        case (.sheet, "row"):
            guard let row, style == nil else {
                reject(parser)
                return
            }
            table.rows.append(row)
            self.row = nil
        default: break
        }
    }
}
