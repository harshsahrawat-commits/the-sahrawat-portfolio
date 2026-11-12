import Foundation
import CoreGraphics
import CoreText
import PDFKit

/// Makes the made-up sample files: text PDFs, locked PDFs, scanned (picture-only) PDFs, CSV, Excel and emails.
/// Everything they contain is invented; nothing here is ever sent anywhere.
enum SampleFiles {
    // MARK: PDF

    static let pageSize = CGRect(x: 0, y: 0, width: 595, height: 842)

    /// A text PDF in a fixed-width font, so table columns line up the way bank statements do.
    /// Long text runs onto more pages. A password locks it the way banks lock e-statements.
    static func pdf(_ lines: [String], password: String? = nil, fontSize: CGFloat = 8.4) -> Data {
        let perPage = Int((pageSize.height - 80) / (fontSize * 1.45))
        let pages = stride(from: 0, to: max(lines.count, 1), by: perPage).map { Array(lines[$0..<min($0 + perPage, lines.count)]) }
        let data = NSMutableData()
        var box = pageSize
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        let font = CTFontCreateWithName("Menlo" as CFString, fontSize, nil)
        for page in pages {
            ctx.beginPDFPage(nil)
            var y = pageSize.height - 44
            for line in page {
                draw(line, font: font, at: CGPoint(x: 36, y: y), in: ctx)
                y -= fontSize * 1.45
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard let password else { return data as Data }
        return lock(data as Data, password: password)
    }

    /// A picture of a printed page with no text layer, like a phone scan. The app has to read it with text recognition.
    static func scannedPDF(_ lines: [String]) -> Data {
        let scale: CGFloat = 2.2
        let w = Int(pageSize.width * scale), h = Int(pageSize.height * scale)
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        bitmap.setFillColor(CGColor(red: 0.99, green: 0.98, blue: 0.95, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
        bitmap.scaleBy(x: scale, y: scale)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        var y = pageSize.height - 60
        for line in lines {
            draw(line, font: font, at: CGPoint(x: 48, y: y), in: bitmap)
            y -= 20
        }
        guard let image = bitmap.makeImage() else { return Data() }
        let data = NSMutableData()
        var box = pageSize
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: pageSize)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    static func draw(_ text: String, font: CTFont, at point: CGPoint, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.05, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }

    static func lock(_ data: Data, password: String) -> Data {
        guard let doc = PDFDocument(data: data) else { return data }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-sample-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard doc.write(to: tmp, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password + "-owner"]),
              let locked = try? Data(contentsOf: tmp) else { return data }
        return locked
    }

    // MARK: CSV and Excel

    static func csv(_ rows: [[String]]) -> Data {
        let text = rows.map { row in
            row.map { cell in cell.contains(",") || cell.contains("\"") ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell }
                .joined(separator: ",")
        }.joined(separator: "\r\n")
        return Data((text + "\r\n").utf8)
    }

    /// A small but real .xlsx workbook (shared strings, one sheet), zipped with the Mac's own zip tool.
    static func xlsx(sheet name: String, rows: [[String]]) throws -> Data {
        var strings: [String] = []
        var index: [String: Int] = [:]
        func col(_ i: Int) -> String {
            var n = i, s = ""
            repeat { s = String(UnicodeScalar(65 + n % 26)!) + s; n = n / 26 - 1 } while n >= 0
            return s
        }
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var sheetRows = ""
        for (r, row) in rows.enumerated() {
            sheetRows += "<row r=\"\(r + 1)\">"
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                let ref = col(c) + String(r + 1)
                if Double(cell) != nil && !cell.hasPrefix("0") || cell == "0" {
                    sheetRows += "<c r=\"\(ref)\"><v>\(cell)</v></c>"
                } else {
                    let i = index[cell] ?? { strings.append(cell); index[cell] = strings.count - 1; return strings.count - 1 }()
                    sheetRows += "<c r=\"\(ref)\" t=\"s\"><v>\(i)</v></c>"
                }
            }
            sheetRows += "</row>"
        }
        let files: [String: String] = [
            "[Content_Types].xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>
            """,
            "_rels/.rels": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """,
            "xl/workbook.xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="\(esc(name))" sheetId="1" r:id="rId1"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/></Relationships>
            """,
            "xl/worksheets/sheet1.xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\(sheetRows)</sheetData></worksheet>
            """,
            "xl/sharedStrings.xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(strings.count)" uniqueCount="\(strings.count)">\(strings.map { "<si><t xml:space=\"preserve\">\(esc($0))</t></si>" }.joined())</sst>
            """,
        ]
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("tsp-sample-xlsx-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        for (path, text) in files {
            let url = dir.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let out = dir.appendingPathComponent("book.xlsx")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = dir
        p.arguments = ["-q", "-X", "-r", out.path, "[Content_Types].xml", "_rels", "xl"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw DatabaseError.message("The sample spreadsheet could not be made.") }
        return try Data(contentsOf: out)
    }

    // MARK: Email

    struct Attachment { var fileName: String; var mimeType: String; var data: Data }

    /// A plain email as a mail server would hand it over (RFC 5322), with optional attachments.
    static func email(from: String, to: String, subject: String, date: Date, body: String, attachments: [Attachment] = []) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Dates.india
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        var out = """
        From: \(from)
        To: \(to)
        Subject: \(subject)
        Date: \(f.string(from: date))
        Message-ID: <\(UUID().uuidString)@sample.invalid>
        MIME-Version: 1.0

        """
        if attachments.isEmpty {
            out += "Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: 8bit\n\n" + body + "\n"
        } else {
            let boundary = "SAMPLE-" + UUID().uuidString
            out += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\n\n"
            out += "--\(boundary)\nContent-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: 8bit\n\n\(body)\n"
            for a in attachments {
                let b64 = a.data.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
                out += "--\(boundary)\nContent-Type: \(a.mimeType); name=\"\(a.fileName)\"\nContent-Disposition: attachment; filename=\"\(a.fileName)\"\nContent-Transfer-Encoding: base64\n\n\(b64)\n"
            }
            out += "--\(boundary)--\n"
        }
        return Data(out.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
    }
}
