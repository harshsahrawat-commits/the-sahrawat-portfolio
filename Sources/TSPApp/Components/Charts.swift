import SwiftUI
import TSPCore

/// 4px lime line on navy, with a soft lime fill and an end dot.
struct LineChart: View {
    let values: [Double]
    var lineColor: Color = .lime

    var body: some View {
        GeometryReader { g in
            let pts = points(in: g.size)
            ZStack(alignment: .topLeading) {
                Path { p in p.move(to: CGPoint(x: 0, y: g.size.height / 2)); p.addLine(to: CGPoint(x: g.size.width, y: g.size.height / 2)) }
                    .stroke(Color.paper.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 6]))
                if pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: g.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height))
                        p.closeSubpath()
                    }
                    .fill(lineColor.opacity(0.22))
                    Path { p in p.addLines(pts) }
                        .stroke(lineColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
                if let last = pts.last {
                    Circle().fill(lineColor).overlay(Circle().strokeBorder(Color.ink, lineWidth: 3))
                        .frame(width: 16, height: 16).position(last)
                }
            }
        }
        .accessibilityLabel("Net worth over time")
    }

    func points(in size: CGSize) -> [CGPoint] {
        guard !values.isEmpty else { return [] }
        let lo = values.min()!, hi = values.max()!
        let span = max(hi - lo, max(abs(hi) * 0.02, 1))
        let top: CGFloat = 12, bottom = size.height - 8
        if values.count == 1 { return [CGPoint(x: size.width, y: (top + bottom) / 2)] }
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) / CGFloat(values.count - 1) * size.width,
                    y: bottom - CGFloat((v - lo) / span) * (bottom - top))
        }
    }
}

/// Donut with segments outlined by ink rings.
struct Donut: View {
    let parts: [(value: Double, color: Color)]
    var thickness: CGFloat = 20

    var body: some View {
        GeometryReader { g in
            let total = max(parts.map(\.value).reduce(0, +), 1)
            let size = min(g.size.width, g.size.height)
            ZStack {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    let start = parts.prefix(i).map(\.value).reduce(0, +) / total
                    let end = start + part.value / total
                    Circle()
                        .trim(from: start, to: max(start, end - 0.004))
                        .stroke(part.color, style: StrokeStyle(lineWidth: thickness))
                        .rotationEffect(.degrees(-90))
                        .padding(thickness / 2 + 4)
                }
                Circle().strokeBorder(Color.ink, lineWidth: 2).padding(3)
                Circle().strokeBorder(Color.ink, lineWidth: 2).padding(thickness + 5)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Bars with a 2px ink border: the latest period solid ink, earlier ones white.
struct MonthBars: View {
    let values: [Double]
    var labels: [String] = []
    var height: CGFloat = 46
    var highlight: Color = .ink
    var selected: Int? = nil
    var onSelect: ((Int) -> Void)? = nil

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                    let hi = max(values.max() ?? 1, 1)
                    let isOn = selected.map { $0 == i } ?? (i == values.count - 1)
                    UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 2, bottomTrailingRadius: 2, topTrailingRadius: 5)
                        .fill(isOn ? highlight : Color.paper)
                        .overlay(UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 2, bottomTrailingRadius: 2, topTrailingRadius: 5)
                            .strokeBorder(Color.ink, lineWidth: 2))
                        .frame(height: max(height * 0.18, height * CGFloat(v / hi)))
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        // Bars react only where a click picks a month; elsewhere (Home) the click goes to the tile.
                        .hoverable(.item, enabled: onSelect != nil).onTapGesture { onSelect?(i) }
                        .allowsHitTesting(onSelect != nil)
                }
            }
            .frame(height: height, alignment: .bottom)
            if !labels.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(labels.enumerated()), id: \.offset) { _, l in
                        Text(l).font(.tsp(11, 700)).frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

/// A horizontal share bar for categories.
struct ShareBar: View {
    let fraction: Double
    var fill: Color = .navy
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5).fill(Color.paper)
                RoundedRectangle(cornerRadius: 5).fill(fill).frame(width: max(8, g.size.width * fraction))
                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.ink, lineWidth: 2)
            }
        }
        .frame(height: 16)
    }
}
