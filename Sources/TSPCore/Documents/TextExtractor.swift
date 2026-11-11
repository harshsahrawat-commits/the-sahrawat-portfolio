import Foundation
import PDFKit
import Vision
import CryptoKit
import UniformTypeIdentifiers

public enum FileKind: String, Sendable {
    case pdf, csv, xlsx, text, image, unsupported

    public static func of(_ url: URL) -> FileKind {
        switch url.pathExtension.lowercased() {
        case "pdf": return .pdf
        case "csv", "tsv": return .csv
        case "xlsx": return .xlsx
        case "txt", "eml", "html", "htm": return .text
        case "png", "jpg", "jpeg", "heic", "tiff", "tif": return .image
        default: return .unsupported
        }
    }
}

public enum ExtractError: Error, LocalizedError, Equatable {
    case locked
    case unreadable(String)
    case unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .locked: return "This file is locked with a password."
        case .unreadable(let s): return "Could not read this file: \(s)"
        case .unsupported(let e): return "Files ending in .\(e) can't be read. Save it as PDF, CSV or XLSX."
        }
    }
}

public struct ExtractedText: Sendable {
    public var text: String
    public var pages: Int
    public var usedOCR: Bool
    /// Name of the keychain entry that opened a locked PDF (never the password).
    public var passwordLabel: String?
}

/// Pulls plain text out of files on the Mac. Locked PDFs are opened with passwords from the keychain,
/// in memory only; the password never leaves this function.
public enum TextExtractor {
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Tries the given passwords (label, secret) in order. Throws `.locked` if none opens the file.
    public static func extract(_ url: URL, passwords: [(label: String, secret: String)] = []) throws -> ExtractedText {
        switch FileKind.of(url) {
        case .pdf: return try pdf(url, passwords: passwords)
        case .csv:
            guard let s = readTextFile(url) else { throw ExtractError.unreadable("not plain text") }
            return ExtractedText(text: CSV.toTable(CSV.parse(s)), pages: 1, usedOCR: false)
        case .xlsx:
            let sheets = try XLSX.read(url)
            let text = sheets.map { "## Sheet: \($0.name)\n" + CSV.toTable($0.rows) }.joined(separator: "\n\n")
            return ExtractedText(text: text, pages: sheets.count, usedOCR: false)
        case .text:
            guard var s = readTextFile(url) else { throw ExtractError.unreadable("not plain text") }
            if ["html", "htm"].contains(url.pathExtension.lowercased()) { s = HTMLText.strip(s) }
            return ExtractedText(text: s, pages: 1, usedOCR: false)
        case .image:
            guard let img = NSImageLoader.cgImage(url) else { throw ExtractError.unreadable("not an image") }
            return ExtractedText(text: try ocr(img), pages: 1, usedOCR: true)
        case .unsupported:
            throw ExtractError.unsupported(url.pathExtension.lowercased())
        }
    }

    static func readTextFile(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    public static func isLocked(_ url: URL) -> Bool {
        guard FileKind.of(url) == .pdf, let doc = PDFDocument(url: url) else { return false }
        return doc.isLocked
    }

    static func pdf(_ url: URL, passwords: [(label: String, secret: String)]) throws -> ExtractedText {
        guard let doc = PDFDocument(url: url) else { throw ExtractError.unreadable("not a valid PDF") }
        var usedLabel: String?
        if doc.isLocked {
            var opened = false
            for p in passwords where doc.unlock(withPassword: p.secret) {
                opened = true
                usedLabel = p.label
                break
            }
            if !opened { throw ExtractError.locked }
        }
        var parts: [String] = []
        var ocrUsed = false
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var text = page.string ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20 {
                // A scanned page: read it with the Mac's own text recognition.
                if let img = render(page) , let t = try? ocr(img), !t.isEmpty {
                    text = t
                    ocrUsed = true
                }
            }
            parts.append("--- Page \(i + 1) ---\n" + text)
        }
        return ExtractedText(text: parts.joined(separator: "\n"), pages: doc.pageCount, usedOCR: ocrUsed, passwordLabel: usedLabel)
    }

    static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2.5
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    static func ocr(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }
}

enum NSImageLoader {
    static func cgImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

public enum HTMLText {
    /// Turns an HTML email into readable text.
    public static func strip(_ html: String) -> String {
        var s = html
        for tag in ["style", "script", "head"] {
            while let r = s.range(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", options: [.regularExpression, .caseInsensitive]) {
                s.removeSubrange(r)
            }
        }
        s = s.replacingOccurrences(of: "<(br|/p|/div|/tr|/li|/h[1-6])[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</t[dh]>", with: " | ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&rsquo;": "'", "&#8377;": "₹", "&rupee;": "₹"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
