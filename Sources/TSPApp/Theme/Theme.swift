import SwiftUI
import AppKit
import CoreText

/// The final look: Friendly tiles in high contrast. Only these colours are used.
extension Color {
    static let ink = Color(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0A / 255)
    static let paper = Color.white
    static let navy = Color(red: 0x14 / 255, green: 0x24 / 255, blue: 0x6B / 255)
    static let lime = Color(red: 0xC6 / 255, green: 0xF4 / 255, blue: 0x32 / 255)
    static let coral = Color(red: 0xFF / 255, green: 0x6B / 255, blue: 0x57 / 255)
    static let muted = Color(red: 0x3A / 255, green: 0x3A / 255, blue: 0x3A / 255)
    static let line = Color(red: 0xD4 / 255, green: 0xD4 / 255, blue: 0xD4 / 255)
    static let track = Color(red: 0xED / 255, green: 0xED / 255, blue: 0xED / 255)
}

/// Bricolage Grotesque (variable), always with even-width digits.
enum TSPFont {
    static var registered = false

    static func register() {
        guard !registered else { return }
        registered = true
        if let url = Bundle.module.url(forResource: "Fonts/BricolageGrotesque", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    private static var cache: [String: NSFont] = [:]

    static func nsFont(_ size: CGFloat, _ weight: CGFloat) -> NSFont {
        let key = "\(size)-\(weight)"
        if let f = cache[key] { return f }
        register()
        let wght: Int = 0x77676874, opsz: Int = 0x6F70737A, wdth: Int = 0x77647468
        let variations: [Int: CGFloat] = [wght: weight, opsz: min(max(size, 12), 96), wdth: 100]
        let attrs: [NSFontDescriptor.AttributeName: Any] = [
            .name: "BricolageGrotesque-Regular",
            NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): variations,
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]],
        ]
        var font = NSFont(descriptor: NSFontDescriptor(fontAttributes: attrs), size: size)
        if font == nil || font?.familyName?.contains("Bricolage") != true {
            let family = NSFontDescriptor(fontAttributes: [.family: "Bricolage Grotesque"]).addingAttributes([
                NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): variations,
            ])
            font = NSFont(descriptor: family, size: size)
        }
        let result = font ?? NSFont.systemFont(ofSize: size, weight: .bold)
        cache[key] = result
        return result
    }
}

extension Font {
    /// The app font at a size and weight (400–800).
    static func tsp(_ size: CGFloat, _ weight: CGFloat = 600) -> Font {
        Font(TSPFont.nsFont(size, weight) as CTFont).monospacedDigit()
    }
    static let pageTitle = Font.tsp(30, 800)
    static let tileTitle = Font.tsp(16, 800)
    static let hero = Font.tsp(50, 800)
    static let tileNumber = Font.tsp(30, 800)
    static let cardNumber = Font.tsp(20, 800)
    static let chip = Font.tsp(13, 800)
    static let body = Font.tsp(14, 500)
    static let bodyStrong = Font.tsp(14, 700)
    static let small = Font.tsp(12.5, 650)
    static let navLabel = Font.tsp(11.5, 600)
}

// MARK: - Shapes and surfaces

struct HardShadow: ViewModifier {
    var radius: CGFloat
    var offset: CGFloat
    var fill: Color
    var dashed = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
                    .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.ink).offset(x: offset, y: offset))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.ink, style: StrokeStyle(lineWidth: 2, dash: dashed ? [6, 4] : []))
            )
    }
}

extension View {
    /// Tiles: 2px ink border, 20px corners, 5px hard shadow.
    func tile(_ fill: Color = .paper, padding: CGFloat = 18) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .topLeading)
            .modifier(HardShadow(radius: 20, offset: 5, fill: fill))
    }
    /// Inner cards: 16px corners, 3px shadow.
    func card(_ fill: Color = .paper, shadow: Bool = true, dashed: Bool = false, padding: CGFloat = 12) -> some View {
        self.padding(padding).modifier(HardShadow(radius: 16, offset: shadow ? 3 : 0, fill: fill, dashed: dashed))
    }
    func outlined(_ radius: CGFloat = 16, fill: Color = .paper, dashed: Bool = false) -> some View {
        self.modifier(HardShadow(radius: radius, offset: 0, fill: fill, dashed: dashed))
    }
}

// MARK: - Icons

/// 24px stroke icons, round ends, in ink.
struct Icon: View {
    let name: String
    var size: CGFloat = 20
    var weight: CGFloat = 2.2

    var body: some View {
        SVGPathShape(data: Icons.paths[name] ?? Icons.paths["file"]!)
            .stroke(style: StrokeStyle(lineWidth: weight * size / 24 * 1.0, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Filled triangles for up and down (the font has no ▲ ▼).
struct Triangle: Shape {
    var up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if up {
            p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}

/// An icon inside a bordered box.
struct IconBox: View {
    let name: String
    var fill: Color = .navy
    var size: CGFloat = 36
    var radius: CGFloat = 10

    var body: some View {
        Icon(name: name, size: size * 0.53)
            .foregroundStyle(fill == .navy || fill == .ink ? Color.paper : Color.ink)
            .frame(width: size, height: size)
            .outlined(radius, fill: fill)
    }
}

enum Icons {
    static let paths: [String: String] = [
        "home": "M3 10.5 12 3l9 7.5V20a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z",
        "hold": "M3 7h18v13H3zM3 7l2.5-3h13L21 7M16 13.5h2",
        "prop": "M4 21V6l8-3 8 3v15M9 21v-4h6v4M8.5 9h1M14.5 9h1M8.5 13h1M14.5 13h1",
        "flow": "M7 19V5M3 9l4-4 4 4M17 5v14M13 15l4 4 4-4",
        "up": "M12 15V4M7.5 8.5 12 4l4.5 4.5M4 15v5h16v-5",
        "res": "M17.5 11a6.5 6.5 0 1 1-13 0 6.5 6.5 0 0 1 13 0zM20 20l-4-4",
        "bell": "M6 9a6 6 0 1 1 12 0c0 6 2.5 8 2.5 8h-17S6 15 6 9zM10 21h4",
        "hist": "M3.5 12a8.5 8.5 0 1 0 2.5-6L3.5 8.5M3.5 4v4.5H8M12 7.5V12l3 2",
        "cal": "M4 6h16v14H4zM4 10h16M8 3v4M16 3v4",
        "people": "M9 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM2.5 20c.6-3.4 3.2-5.5 6.5-5.5s5.9 2.1 6.5 5.5M16 4.3a3.5 3.5 0 0 1 0 6.4M18 14.8c2 .7 3.2 2.5 3.5 5.2",
        "person": "M12 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM5 20c.7-3.4 3.4-5.5 7-5.5s6.3 2.1 7 5.5",
        "wallet": "M3 7.5A2.5 2.5 0 0 1 5.5 5H19v4M3 7.5V18a2 2 0 0 0 2 2h15V9H5.5A2.5 2.5 0 0 1 3 7.5zM16.5 14.5h.01",
        "pie": "M12 3v9h9A9 9 0 1 1 12 3zM15 3.5A9 9 0 0 1 20.5 9H15z",
        "chartUp": "M3 20h18M5 16l5-5 3 3 6-7M14 7h5v5",
        "chartDown": "M3 20h18M5 7l5 5 3-3 6 7M14 16h5v-5",
        "globe": "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0zM3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z",
        "gold": "M4 19h7l-1.5-5h-4zM13 19h7l-1.5-5h-4zM8.5 12h7L14 7h-4z",
        "bank": "M3 9.5 12 4l9 5.5M5 10v8M9.5 10v8M14.5 10v8M19 10v8M3 20h18",
        "shield": "M12 3l7.5 3v5.5c0 4.6-3.2 8.3-7.5 9.5-4.3-1.2-7.5-4.9-7.5-9.5V6zM8.8 12l2.2 2.2 4.2-4.4",
        "clock": "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0zM12 7v5l3 2",
        "coins": "M12 8c4.4 0 8-1.1 8-2.5S16.4 3 12 3 4 4.1 4 5.5 7.6 8 12 8zM4 5.5v4C4 10.9 7.6 12 12 12s8-1.1 8-2.5v-4M4 9.5v4c0 1.4 3.6 2.5 8 2.5s8-1.1 8-2.5v-4M4 13.5v4c0 1.4 3.6 2.5 8 2.5s8-1.1 8-2.5v-4",
        "moneyIn": "M12 3v11M7.5 9.5 12 14l4.5-4.5M4 15v5h16v-5",
        "moneyOut": "M12 14V3M7.5 7.5 12 3l4.5 4.5M4 15v5h16v-5",
        "minus": "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0zM8 12h8",
        "spark": "M12 3l1.8 4.7L18.5 9.5l-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8zM19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8z",
        "file": "M6 3h8l4 4v14H6zM14 3v4h4",
        "right": "M5 12h14M13 6l6 6-6 6",
        "left": "M19 12H5M11 6l-6 6 6 6",
        "sidebar": "M3 5h18v14H3zM9 5v14",
        "chevLeft": "M15 6l-6 6 6 6",
        "chevRight": "M9 6l6 6-6 6",
        "pulse": "M3 12h4l2.5-6 5 12 2.5-6h4",
        "funds": "M4 20V11M10 20V5M16 20v-6M2 20h20",
        "fd": "M5 11h14v10H5zM8 11V7.5a4 4 0 0 1 8 0V11M12 15v2",
        "ppf": "M12 21v-8M12 13C12 8 8.5 5 4 5c0 5 3.5 8 8 8zM12 15.5c0-4 3-7 8-7 0 4-3 7-8 7z",
        "loan": "M3 7h18v10H3zM6.5 12h.01M17.5 12h.01M12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5z",
        "gear": "M12 15.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM19.4 13.5l1.6 1.2-2 3.4-1.9-.7a7 7 0 0 1-2 1.2L14.8 21h-4l-.3-2.4a7 7 0 0 1-2-1.2l-1.9.7-2-3.4 1.6-1.2a7 7 0 0 1 0-3L4.6 9.3l2-3.4 1.9.7a7 7 0 0 1 2-1.2L10.8 3h4l.3 2.4a7 7 0 0 1 2 1.2l1.9-.7 2 3.4-1.6 1.2a7 7 0 0 1 0 3z",
        "lock": "M5 11h14v10H5zM8 11V7.5a4 4 0 0 1 8 0V11",
        "mail": "M3 6h18v12H3zM3 6.5l9 6.5 9-6.5",
        "check": "M5 12.5l4.5 4.5L19 7",
        "question": "M9.5 9a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .9-1 1.6V14M12 17.5h.01",
        "alert": "M12 6.5v7M12 17.5h.01",
        "plus": "M12 5v14M5 12h14",
        "close": "M6 6l12 12M18 6 6 18",
        "edit": "M4 20h4L19 9l-4-4L4 16zM13.5 6.5l4 4",
        "trash": "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13M10 11v5M14 11v5",
        "refresh": "M20 11a8 8 0 1 0-2.3 5.7M20 4v7h-7",
        "undo": "M9 14 4 9l5-5M4 9h10.5a5.5 5.5 0 0 1 0 11H11",
        "drive": "M3 15h18v5H3zM5 15l2-10h10l2 10M17 17.5h.01",
        "key": "M15 3.5a5.5 5.5 0 1 1-5.2 7.3L3 17.5V21h3.5v-2.5H9V16h2.5l1.3-1.3A5.5 5.5 0 0 1 15 3.5zM16.5 8h.01",
        "eye": "M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z",
        "doc": "M6 3h8l4 4v14H6zM14 3v4h4M9 12h6M9 16h6",
        "tag": "M3 12V4h8l10 10-8 8zM7.5 7.5h.01",
        "folder": "M3 6.5h6l2 2h10V19H3z",
    ]
}
