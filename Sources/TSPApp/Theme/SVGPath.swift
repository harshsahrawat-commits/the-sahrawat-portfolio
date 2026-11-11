import SwiftUI

/// Draws SVG path data (the look's 24×24 stroke icons) as a SwiftUI shape.
struct SVGPathShape: Shape {
    let data: String

    func path(in rect: CGRect) -> Path {
        let base = SVGPathParser.parse(data)
        let scale = min(rect.width, rect.height) / 24
        let t = CGAffineTransform(translationX: rect.minX + (rect.width - 24 * scale) / 2, y: rect.minY + (rect.height - 24 * scale) / 2)
            .scaledBy(x: scale, y: scale)
        return base.applying(t)
    }
}

enum SVGPathParser {
    private static var cache: [String: Path] = [:]
    private static let lock = NSLock()

    static func parse(_ d: String) -> Path {
        lock.lock(); defer { lock.unlock() }
        if let p = cache[d] { return p }
        let p = build(d)
        cache[d] = p
        return p
    }

    private static func tokens(_ d: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var seenDot = false
        var prevWasE = false
        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" {
                if !cur.isEmpty { out.append(cur); cur = "" }
                out.append(String(ch)); seenDot = false; prevWasE = false
            } else if ch == "," || ch == " " || ch == "\n" || ch == "\t" {
                if !cur.isEmpty { out.append(cur); cur = "" }
                seenDot = false; prevWasE = false
            } else if ch == "-" && !cur.isEmpty && !prevWasE {
                out.append(cur); cur = "-"; seenDot = false
            } else if ch == "." {
                if seenDot { out.append(cur); cur = "." } else { cur.append(ch) }
                seenDot = true; prevWasE = false
            } else {
                cur.append(ch)
                prevWasE = (ch == "e" || ch == "E")
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func build(_ d: String) -> Path {
        var path = Path()
        let t = tokens(d)
        var i = 0
        var cmd: Character = "M"
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCtrl: CGPoint? = nil
        func num() -> CGFloat { defer { i += 1 }; return i < t.count ? CGFloat(Double(t[i]) ?? 0) : 0 }
        while i < t.count {
            if let c = t[i].first, t[i].count == 1, c.isLetter { cmd = c; i += 1 }
            let rel = cmd.isLowercase
            switch cmd.uppercased().first! {
            case "M":
                var p = CGPoint(x: num(), y: num()); if rel { p.x += cur.x; p.y += cur.y }
                path.move(to: p); cur = p; start = p; lastCtrl = nil
                cmd = rel ? "l" : "L"
            case "L":
                var p = CGPoint(x: num(), y: num()); if rel { p.x += cur.x; p.y += cur.y }
                path.addLine(to: p); cur = p; lastCtrl = nil
            case "H":
                var x = num(); if rel { x += cur.x }
                cur = CGPoint(x: x, y: cur.y); path.addLine(to: cur); lastCtrl = nil
            case "V":
                var y = num(); if rel { y += cur.y }
                cur = CGPoint(x: cur.x, y: y); path.addLine(to: cur); lastCtrl = nil
            case "C":
                var c1 = CGPoint(x: num(), y: num()), c2 = CGPoint(x: num(), y: num()), p = CGPoint(x: num(), y: num())
                if rel { c1 = c1 + cur; c2 = c2 + cur; p = p + cur }
                path.addCurve(to: p, control1: c1, control2: c2); cur = p; lastCtrl = c2
            case "S":
                var c2 = CGPoint(x: num(), y: num()), p = CGPoint(x: num(), y: num())
                if rel { c2 = c2 + cur; p = p + cur }
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                path.addCurve(to: p, control1: c1, control2: c2); cur = p; lastCtrl = c2
            case "Q":
                var c = CGPoint(x: num(), y: num()), p = CGPoint(x: num(), y: num())
                if rel { c = c + cur; p = p + cur }
                path.addQuadCurve(to: p, control: c); cur = p; lastCtrl = c
            case "A":
                let rx = num(), ry = num(), rot = num()
                let large = flagValue(t, &i), sweep = flagValue(t, &i)
                var p = CGPoint(x: num(), y: num()); if rel { p = p + cur }
                addArc(&path, from: cur, to: p, rx: rx, ry: ry, angle: rot, large: large, sweep: sweep)
                cur = p; lastCtrl = nil
            case "Z":
                path.closeSubpath(); cur = start; lastCtrl = nil
            default:
                i += 1
            }
        }
        return path
    }

    private static func flagValue(_ t: [String], _ i: inout Int) -> Bool {
        guard i < t.count else { return false }
        let v = t[i] == "1" || t[i].hasPrefix("1")
        i += 1
        return v
    }

    /// Converts an SVG arc to Bézier curves (SVG spec, appendix F.6).
    private static func addArc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat,
                               angle: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 0, ry > 0, p0 != p1 else { path.addLine(to: p1); return }
        let phi = angle * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy, y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry, cy1 = -coef * ry * x1 / rx
        let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2
        let cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2
        func ang(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = ang(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var dTheta = ang((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        if sweep && dTheta < 0 { dTheta += 2 * .pi }
        let segments = Int(ceil(abs(dTheta) / (.pi / 2)))
        let delta = dTheta / CGFloat(segments)
        let k = 4.0 / 3.0 * tan(delta / 4)
        var t1 = theta1
        for _ in 0..<segments {
            let t2 = t1 + delta
            let cos1 = cos(t1), sin1 = sin(t1), cos2 = cos(t2), sin2 = sin(t2)
            let e1 = CGPoint(x: cos1 - k * sin1, y: sin1 + k * cos1)
            let e2 = CGPoint(x: cos2 + k * sin2, y: sin2 - k * cos2)
            let e3 = CGPoint(x: cos2, y: sin2)
            func map(_ p: CGPoint) -> CGPoint {
                CGPoint(x: cx + rx * p.x * cosP - ry * p.y * sinP, y: cy + rx * p.x * sinP + ry * p.y * cosP)
            }
            path.addCurve(to: map(e3), control1: map(e1), control2: map(e2))
            t1 = t2
        }
    }
}

private func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
