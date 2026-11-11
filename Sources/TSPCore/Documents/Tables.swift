import Foundation

/// Minimal CSV reading (quoted fields, commas or tabs).
public enum CSV {
    public static func parse(_ text: String) -> [[String]] {
        let delimiter: Character = (text.split(separator: "\n").first?.filter { $0 == "\t" }.count ?? 0) >
            (text.split(separator: "\n").first?.filter { $0 == "," }.count ?? 0) ? "\t" : ","
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = Array(text)
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else { field.append(c) }
            } else {
                switch c {
                case "\"": inQuotes = true
                case delimiter: row.append(field); field = ""
                case "\r": break
                case "\n": row.append(field); rows.append(row); row = []; field = ""
                default: field.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    /// A plain pipe table that reads well for both people and Claude.
    public static func toTable(_ rows: [[String]]) -> String {
        rows.map { $0.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ") }.joined(separator: "\n")
    }
}

/// Reads .xlsx workbooks (a zip of XML files) using the Mac's built-in unzip.
public enum XLSX {
    public struct Sheet { public var name: String; public var rows: [[String]] }

    public static func read(_ url: URL) throws -> [Sheet] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-xlsx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-qq", "-o", url.path, "-d", tmp.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ExtractError.unreadable("the spreadsheet could not be opened") }

        let shared = (try? Data(contentsOf: tmp.appendingPathComponent("xl/sharedStrings.xml"))).map(SharedStrings.parse) ?? []
        let workbook = (try? Data(contentsOf: tmp.appendingPathComponent("xl/workbook.xml"))).map(SheetNames.parse) ?? []
        let rels = (try? Data(contentsOf: tmp.appendingPathComponent("xl/_rels/workbook.xml.rels"))).map(Rels.parse) ?? [:]
        var sheets: [Sheet] = []
        for (name, rid) in workbook {
            guard let target = rels[rid] else { continue }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            guard let data = try? Data(contentsOf: tmp.appendingPathComponent(path)) else { continue }
            sheets.append(Sheet(name: name, rows: SheetRows.parse(data, shared: shared)))
        }
        return sheets
    }

    final class SharedStrings: NSObject, XMLParserDelegate {
        var items: [String] = []; var current = ""; var inT = false; var inSI = false
        static func parse(_ data: Data) -> [String] {
            let d = SharedStrings(); let p = XMLParser(data: data); p.delegate = d; p.parse(); return d.items
        }
        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if e == "si" { inSI = true; current = "" }
            if e == "t" { inT = true }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { if inT && inSI { current += s } }
        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "t" { inT = false }
            if e == "si" { items.append(current); inSI = false }
        }
    }

    final class SheetNames: NSObject, XMLParserDelegate {
        var sheets: [(String, String)] = []
        static func parse(_ data: Data) -> [(String, String)] {
            let d = SheetNames(); let p = XMLParser(data: data); p.delegate = d; p.parse(); return d.sheets
        }
        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if e == "sheet", let n = a["name"], let r = a["r:id"] { sheets.append((n, r)) }
        }
    }

    final class Rels: NSObject, XMLParserDelegate {
        var map: [String: String] = [:]
        static func parse(_ data: Data) -> [String: String] {
            let d = Rels(); let p = XMLParser(data: data); p.delegate = d; p.parse(); return d.map
        }
        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if e == "Relationship", let id = a["Id"], let t = a["Target"] { map[id] = t }
        }
    }

    final class SheetRows: NSObject, XMLParserDelegate {
        let shared: [String]
        var rows: [[String]] = []; var row: [Int: String] = [:]
        var cellRef = ""; var cellType = ""; var value = ""; var inV = false; var inIS = false
        init(shared: [String]) { self.shared = shared }
        static func parse(_ data: Data, shared: [String]) -> [[String]] {
            let d = SheetRows(shared: shared); let p = XMLParser(data: data); p.delegate = d; p.parse(); return d.rows
        }
        static func column(_ ref: String) -> Int {
            var n = 0
            for ch in ref.uppercased() { guard let a = ch.asciiValue, a >= 65, a <= 90 else { break }; n = n * 26 + Int(a - 64) }
            return max(n - 1, 0)
        }
        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch e {
            case "row": row = [:]
            case "c": cellRef = a["r"] ?? ""; cellType = a["t"] ?? ""; value = ""
            case "v": inV = true
            case "is": inIS = true
            case "t": if inIS { inV = true }
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { if inV { value += s } }
        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            switch e {
            case "v", "t": inV = false
            case "is": inIS = false
            case "c":
                var text = value
                if cellType == "s", let i = Int(value), i < shared.count { text = shared[i] }
                row[SheetRows.column(cellRef)] = text
            case "row":
                if let maxCol = row.keys.max() {
                    rows.append((0...maxCol).map { row[$0] ?? "" })
                }
            default: break
            }
        }
    }
}
