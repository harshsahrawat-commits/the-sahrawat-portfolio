import SwiftUI
import TSPCore

// MARK: - Chips

struct Chip: View {
    let text: String
    var fill: Color = .paper
    var textColor: Color = .ink
    var border: Color = .ink
    var icon: String? = nil
    var size: CGFloat = 13
    /// Shortens with "…" when the row is narrow, instead of pushing the page wider (Harsh's own labels, up to 40
    /// letters: screen check of pull request 156).
    var shortens = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Icon(name: icon, size: size + 1, weight: 2.6) }
            Text(text).font(.tsp(size, 800)).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(Capsule().fill(fill))
        .overlay(Capsule().strokeBorder(border, lineWidth: 2))
        .fixedSize(horizontal: !shortens, vertical: true)
    }
}

/// ▲ on lime for up, ▼ on coral for down. Black text always.
struct ChangeChip: View {
    let amount: Double
    var suffix: String = ""
    var short = true
    /// The amount is in dollars (a US holding shown in dollars).
    var dollars = false

    var body: some View {
        let up = amount >= 0
        HStack(spacing: 5) {
            Triangle(up: up).fill(Color.ink).frame(width: 9, height: 8)
            // Dollars: whole dollars, with cents under $100 so a small change never reads "$0".
            Text((dollars ? Money.dollars(abs(amount), cents: abs(amount) < 100) : short ? Money.short(abs(amount)) : Money.full(abs(amount))) + suffix)
                .font(.chip).lineLimit(1)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(Capsule().fill(up ? Color.lime : Color.coral))
        .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
        .fixedSize()
    }
}

struct PercentChip: View {
    let value: Double
    var body: some View {
        let up = value >= 0
        HStack(spacing: 4) {
            Triangle(up: up).fill(Color.ink).frame(width: 8, height: 7)
            Text(Money.percent(abs(value))).font(.tsp(12, 800))
        }
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Capsule().fill(up ? Color.lime : Color.coral))
        .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
        .fixedSize()
    }
}

/// "? not sure" badge: black circle with a question mark.
struct NotSureBadge: View {
    var body: some View {
        Icon(name: "question", size: 13, weight: 3)
            .foregroundStyle(Color.paper)
            .frame(width: 20, height: 20)
            .background(Circle().fill(Color.ink))
            .help("Not sure: please check")
    }
}

/// "!" on coral: needs you.
struct AlertBadge: View {
    var body: some View {
        Icon(name: "alert", size: 13, weight: 3)
            .frame(width: 20, height: 20)
            .background(Circle().fill(Color.coral))
            .overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
    }
}

struct DoneBadge: View {
    var body: some View {
        Icon(name: "check", size: 12, weight: 3).foregroundStyle(Color.paper)
            .frame(width: 20, height: 20).background(Circle().fill(Color.ink))
    }
}

/// "as of" date chip.
struct AsOf: View {
    let date: String?
    var onDark = false
    var body: some View {
        if let date {
            HStack(spacing: 4) {
                Icon(name: "clock", size: 12, weight: 2.4)
                Text(Dates.short(date)).font(.tsp(11.5, 700))
            }
            .foregroundStyle(onDark ? Color.paper : Color.muted)
        } else {
            // Keeps its column when there is no date, so the rest of the row stays lined up.
            Color.clear.frame(height: 1)
        }
    }
}

/// Quiet owner label: whose name the item is in.
struct OwnerLabel: View {
    let personId: Int?
    @EnvironmentObject var app: AppState
    var body: some View {
        if let p = app.people.first(where: { $0.id == personId }) {
            Text(p.label).font(.tsp(11, 700)).foregroundStyle(Color.muted).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(Color.line, lineWidth: 1.5))
                .fixedSize()
        }
    }
}

// MARK: - Buttons

struct TSPButtonStyle: ButtonStyle {
    enum Kind { case primary, ink, plain, coral }
    var kind: Kind = .primary
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        TSPButtonBody(configuration: configuration, kind: kind, small: small)
    }
}

/// A button that lifts on hover (its shadow grows by a point) and presses flat into its shadow when clicked.
/// White buttons also turn light grey on hover, so every button shows it can be clicked.
private struct TSPButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: TSPButtonStyle.Kind
    let small: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let base: Color = switch kind { case .primary: .lime; case .ink: .ink; case .plain: .paper; case .coral: .coral }
        let lifted = hovering && enabled && !configuration.isPressed
        let fill = kind == .plain && lifted ? Color.track : base
        let pressed = configuration.isPressed
        let depth: CGFloat = small ? 2 : 3
        let shadow: CGFloat = pressed ? 0 : (lifted ? depth + 1 : depth)
        let shape = RoundedRectangle(cornerRadius: small ? 10 : 14, style: .continuous)
        configuration.label
            .font(.tsp(small ? 13 : 14, 800))
            .foregroundStyle(kind == .ink ? Color.paper : Color.ink)
            .padding(.horizontal, small ? 12 : 16)
            .frame(minHeight: small ? 32 : 44)
            .background(shape.fill(fill).background(shape.fill(Color.ink).offset(x: shadow, y: shadow)))
            .overlay(shape.strokeBorder(Color.ink, lineWidth: 2))
            .offset(x: pressed ? depth : (lifted ? -1 : 0), y: pressed ? depth : (lifted ? -1 : 0))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .pointerStyle(enabled ? .link : .default)
            .animation(.easeOut(duration: 0.12), value: lifted)
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// Hover feedback for anything clickable that isn't a styled button: list rows, menu items, cards and tiles.
enum HoverLook { case row, item, tile }

struct Hoverable: ViewModifier {
    var look: HoverLook
    var enabled: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        let on = hovering && enabled
        Group {
            switch look {
            case .row:
                // A light grey band behind the row, a little wider than its content.
                content.background(RoundedRectangle(cornerRadius: 10).fill(on ? Color.track : .clear).padding(.horizontal, -8))
            case .item:
                content.background(Capsule().fill(on ? Color.track : .clear))
            case .tile:
                // Tiles lift slightly and darken a touch.
                content.scaleEffect(on ? 1.012 : 1).brightness(on ? -0.025 : 0)
            }
        }
        .onHover { hovering = $0 }
        .pointerStyle(enabled ? .link : .default)
        .animation(.easeOut(duration: 0.12), value: on)
    }
}

extension View {
    func hoverable(_ look: HoverLook = .row, enabled: Bool = true) -> some View { modifier(Hoverable(look: look, enabled: enabled)) }
}

extension ButtonStyle where Self == TSPButtonStyle {
    static var primary: TSPButtonStyle { TSPButtonStyle(kind: .primary) }
    static var inkButton: TSPButtonStyle { TSPButtonStyle(kind: .ink) }
    static var plainButton: TSPButtonStyle { TSPButtonStyle(kind: .plain) }
    static var smallPrimary: TSPButtonStyle { TSPButtonStyle(kind: .primary, small: true) }
    static var smallInk: TSPButtonStyle { TSPButtonStyle(kind: .ink, small: true) }
    static var smallPlain: TSPButtonStyle { TSPButtonStyle(kind: .plain, small: true) }
    static var smallCoral: TSPButtonStyle { TSPButtonStyle(kind: .coral, small: true) }
}

struct IconButton: View {
    let icon: String
    let label: String
    var badge: Int = 0
    /// Lit (lime) while what it opens is showing.
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(name: icon, size: 20).frame(width: 40, height: 40)
        }
        .buttonStyle(TSPButtonStyle(kind: active ? .primary : .plain))
        .animation(.easeOut(duration: 0.2), value: active)
        .overlay(alignment: .topTrailing) {
            if badge > 0 {
                Text("\(badge)").font(.tsp(12, 800)).padding(.horizontal, 5).frame(minWidth: 22, minHeight: 22)
                    .background(Capsule().fill(Color.coral)).overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
                    .offset(x: 9, y: -9)
            }
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Tile parts

struct TileHeader<Trailing: View>: View {
    let icon: String
    let title: String
    var iconFill: Color = .navy
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            IconBox(name: icon, fill: iconFill)
            Text(title).font(.tileTitle).lineLimit(1)
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension TileHeader where Trailing == EmptyView {
    init(icon: String, title: String, iconFill: Color = .navy) {
        self.icon = icon; self.title = title; self.iconFill = iconFill; self.trailing = { EmptyView() }
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).font(.pageTitle).kerning(-0.6)
            if let subtitle { Chip(text: subtitle) }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// A big number with a small label above.
struct Stat: View {
    let label: String
    let value: String
    var big = false
    var onDark = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.small).foregroundStyle(onDark ? Color.paper : Color.muted)
            Text(value).font(big ? .tileNumber : .cardNumber).kerning(-0.4).lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

/// 10-block meter for progress (e.g. share kept, share repaid).
struct BlockMeter: View {
    let fraction: Double
    var fill: Color = .navy
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<10, id: \.self) { i in
                RoundedRectangle(cornerRadius: 5).fill(Double(i) < (fraction * 10).rounded() ? fill : Color.paper)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.ink, lineWidth: 2))
                    .frame(height: 22)
            }
        }
        .accessibilityLabel("\(Money.whole(fraction * 100)) percent")
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            IconBox(name: icon, fill: .lime, size: 52, radius: 14)
            Text(title).font(.tsp(18, 800))
            if let detail { Text(detail).font(.body).foregroundStyle(Color.muted).multilineTextAlignment(.center) }
            if let actionTitle, let action {
                Button(action: action) { HStack { Icon(name: "plus", size: 16); Text(actionTitle) } }.buttonStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

// MARK: - Person switch

struct PersonSwitch: View {
    @EnvironmentObject var app: AppState
    /// In a narrow window, only the person shown keeps their name; the others show just the icon (name on hover).
    var namesOnlyWhenChosen = false

    var body: some View {
        HStack(spacing: 0) {
            option(nil, "Everyone", "people")
            ForEach(app.people) { p in option(p.id, p.label, "person") }
        }
        .padding(3)
        .background(Capsule().fill(Color.paper).background(Capsule().fill(Color.ink).offset(x: 3, y: 3)))
        .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
    }

    func option(_ id: Int?, _ label: String, _ icon: String) -> some View {
        let on = app.person == id
        return Button {
            app.person = id
        } label: {
            HStack(spacing: 6) {
                Icon(name: icon, size: 15)
                // Names never break in the middle ("Mothe r"): each keeps its whole width, and the top bar picks a
                // narrower layout instead (TopBar).
                if on || !namesOnlyWhenChosen { Text(label).font(.tsp(13, 700)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(on ? Color.paper : Color.ink)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(on ? Color.navy : Color.clear))
            .contentShape(Capsule())
            .hoverable(.item, enabled: !on)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Form fields

struct FieldRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.small)
            content()
        }
    }
}

struct TSPTextField: View {
    let placeholder: String
    @Binding var text: String
    var secure = false

    var body: some View {
        Group {
            if secure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
        }
        .textFieldStyle(.plain)
        .font(.tsp(14, 600))
        .padding(.horizontal, 12).frame(height: 38)
        .outlined(10)
    }
}

struct TSPPicker: View {
    let options: [(String, String)]  // value, label
    @Binding var selection: String
    var body: some View {
        Menu {
            ForEach(options, id: \.0) { o in Button(o.1) { selection = o.0 } }
        } label: {
            HStack {
                Text(options.first { $0.0 == selection }?.1 ?? "Choose").font(.tsp(14, 600))
                Spacer()
                Icon(name: "right", size: 14).rotationEffect(.degrees(90))
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 12).frame(height: 38)
            .outlined(10)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .hoverable(.tile)
    }
}

/// A row in a list table.
struct ListRow<Content: View>: View {
    var notSure = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 12) { content() }
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(Color.line).frame(height: 1.5) }
    }
}

struct ColumnHeader: View {
    let titles: [(String, CGFloat?, Alignment)]
    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(titles.enumerated()), id: \.offset) { _, t in
                Text(t.0).font(.tsp(12, 700)).foregroundStyle(Color.muted)
                    .frame(width: t.1, alignment: t.2)
                    .frame(maxWidth: t.1 == nil ? .infinity : nil, alignment: t.2)
            }
        }
        .padding(.bottom, 4)
    }
}
