import AppKit
import SwiftUI

/// Line icon in the fenny.app style: 24×24 grid, one
/// stroke in the current foreground colour, round caps and joins, no fills. Replaces SF Symbols
/// everywhere in the app UI.
///
///     FennyIcon(.gear, size: 16)
///         .foregroundStyle(Color.fennyTextSecondary)
struct FennyIcon: View {
    var name: FennyIconName
    var size: CGFloat = 16
    /// Stroke width in the 24-unit grid, overriding the default. By default the line stays thin like
    /// the site's (1.4 at 24 px, 1.6 on the 64 px doodles): ≈1.3 pt at menu size, never above 1.9 pt.
    var weight: CGFloat? = nil

    init(_ name: FennyIconName, size: CGFloat = 16, weight: CGFloat? = nil) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    private var lineWidth: CGFloat {
        if let weight { return max(1, weight * size / 24) }
        return min(max(1.15 + (size - 12) * 0.03, 1.15), 1.9)
    }

    var body: some View {
        ZStack {
            IconShape(elements: name.elements, filled: false)
                .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            if name.elements.contains(where: \.isFill) {
                IconShape(elements: name.elements, filled: true).fill()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One drawing element of an icon, in the 24×24 grid (SVG semantics).
enum IconElement: Sendable {
    case path(String)
    case rect(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, r: CGFloat)
    case circle(cx: CGFloat, cy: CGFloat, r: CGFloat)
    /// Filled (no stroke) — dots, e.g. the «i» in info.
    case fillCircle(cx: CGFloat, cy: CGFloat, r: CGFloat)

    var isFill: Bool { if case .fillCircle = self { true } else { false } }

    func path() -> Path {
        switch self {
        case .path(let d):
            return SVGPath.parse(d)
        case .rect(let x, let y, let w, let h, let r):
            return Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r, style: .circular)
        case .circle(let cx, let cy, let r), .fillCircle(let cx, let cy, let r):
            return Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        }
    }
}

/// Draws the elements scaled from the 24-unit grid into the frame.
struct IconShape: Shape {
    var elements: [IconElement]
    var filled: Bool

    func path(in rect: CGRect) -> Path {
        var combined = Path()
        for element in elements where element.isFill == filled {
            combined.addPath(element.path())
        }
        let scale = min(rect.width, rect.height) / 24
        let transform = CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
            .scaledBy(x: scale, y: scale)
        return combined.applying(transform)
    }
}

// MARK: - SVG path data

/// Minimal SVG path-data parser (M L H V C S Q T A Z, absolute and relative, compact number syntax
/// like `1.5.5` or `-.8`). Enough for the site's icon paths copied verbatim.
enum SVGPath {
    static func parse(_ d: String) -> Path {
        var scanner = Scanner(Array(d.utf8))
        var path = Path()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint? = nil      // for S
        var lastQuadControl: CGPoint? = nil  // for T
        var command: UInt8 = 0

        while true {
            scanner.skipSeparators()
            guard let byte = scanner.peek() else { break }
            if isCommand(byte) {
                command = byte
                scanner.advance()
            } else if command == 0 {
                break
            }
            let relative = command >= 97 // lowercase
            let base = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }

            switch command | 0x20 { // lowercase
            case UInt8(ascii: "m"):
                guard let p = point() else { return path }
                path.move(to: p)
                current = p; start = p
                // Further pairs are implicit line-tos.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
                lastControl = nil; lastQuadControl = nil
            case UInt8(ascii: "l"):
                guard let p = point() else { return path }
                path.addLine(to: p); current = p
                lastControl = nil; lastQuadControl = nil
            case UInt8(ascii: "h"):
                guard let x = scanner.number() else { return path }
                current = CGPoint(x: (relative ? current.x : 0) + x, y: current.y)
                path.addLine(to: current)
                lastControl = nil; lastQuadControl = nil
            case UInt8(ascii: "v"):
                guard let y = scanner.number() else { return path }
                current = CGPoint(x: current.x, y: (relative ? current.y : 0) + y)
                path.addLine(to: current)
                lastControl = nil; lastQuadControl = nil
            case UInt8(ascii: "c"):
                guard let c1 = point(), let c2 = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                current = p; lastControl = c2; lastQuadControl = nil
            case UInt8(ascii: "s"):
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let c2 = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                current = p; lastControl = c2; lastQuadControl = nil
            case UInt8(ascii: "q"):
                guard let c = point(), let p = point() else { return path }
                path.addQuadCurve(to: p, control: c)
                current = p; lastQuadControl = c; lastControl = nil
            case UInt8(ascii: "t"):
                let c = lastQuadControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let p = point() else { return path }
                path.addQuadCurve(to: p, control: c)
                current = p; lastQuadControl = c; lastControl = nil
            case UInt8(ascii: "a"):
                guard let rx = scanner.number(), let ry = scanner.number(), let rotation = scanner.number(),
                      let large = scanner.flag(), let sweep = scanner.flag(), let p = point() else { return path }
                addArc(to: &path, from: current, to: p, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                current = p; lastControl = nil; lastQuadControl = nil
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = start; lastControl = nil; lastQuadControl = nil
                command = 0
            default:
                return path
            }
        }
        return path
    }

    private static func isCommand(_ b: UInt8) -> Bool {
        switch b | 0x20 {
        case UInt8(ascii: "m"), UInt8(ascii: "l"), UInt8(ascii: "h"), UInt8(ascii: "v"), UInt8(ascii: "c"),
             UInt8(ascii: "s"), UInt8(ascii: "q"), UInt8(ascii: "t"), UInt8(ascii: "a"), UInt8(ascii: "z"):
            return b != UInt8(ascii: "e") && b != UInt8(ascii: "E")
        default:
            return false
        }
    }

    /// Endpoint arc → center parameterization → cubic segments (SVG spec, F.6.5).
    private static func addArc(to path: inout Path, from p0: CGPoint, to p1: CGPoint,
                               rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 0, ry > 0, p0 != p1 else { path.addLine(to: p1); return }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coef = den == 0 ? 0 : (max(0, num) / den).squareRoot()
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1p / ry
        let cyp = -coef * ry * x1p / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4.0 / 3.0 * tan(step / 4)
        func onEllipse(_ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cosPhi - ry * sin(t) * sinPhi,
                    y: cy + rx * cos(t) * sinPhi + ry * sin(t) * cosPhi)
        }
        func derivative(_ t: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cosPhi - ry * cos(t) * sinPhi,
                    y: -rx * sin(t) * sinPhi + ry * cos(t) * cosPhi)
        }
        var t = theta1
        for i in 0..<segments {
            let t2 = t + step
            let a = onEllipse(t), b = onEllipse(t2)
            let da = derivative(t), db = derivative(t2)
            let end = i == segments - 1 ? p1 : b
            path.addCurve(to: end,
                          control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y),
                          control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t = t2
        }
    }

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func advance() { index += 1 }

        mutating func skipSeparators() {
            while let b = peek(), b == 32 || b == 44 || b == 9 || b == 10 || b == 13 { advance() }
        }

        /// Arc flags may be written without separators («a1 1 0 01 2 2»).
        mutating func flag() -> Bool? {
            skipSeparators()
            guard let b = peek(), b == UInt8(ascii: "0") || b == UInt8(ascii: "1") else { return nil }
            advance()
            return b == UInt8(ascii: "1")
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if let b = peek(), b == UInt8(ascii: "-") || b == UInt8(ascii: "+") { advance() }
            var sawDot = false, sawDigit = false
            while let b = peek() {
                if b >= 48 && b <= 57 { sawDigit = true; advance() }
                else if b == UInt8(ascii: "."), !sawDot { sawDot = true; advance() }
                else { break }
            }
            if sawDigit, let b = peek(), b == UInt8(ascii: "e") || b == UInt8(ascii: "E") {
                advance()
                if let s = peek(), s == UInt8(ascii: "-") || s == UInt8(ascii: "+") { advance() }
                while let d = peek(), d >= 48 && d <= 57 { advance() }
            }
            guard sawDigit, let text = String(bytes: bytes[begin..<index], encoding: .ascii),
                  let value = Double(text) else { index = begin; return nil }
            return CGFloat(value)
        }
    }
}

// MARK: - Inline (inside Text)

extension FennyIcon {
    @MainActor private static var inlineCache: [String: NSImage] = [:]

    /// The icon as a template image, for interpolating into `Text` («клавиши \(…)»). Takes the text's
    /// colour. Rendered once per name/size.
    @MainActor
    static func inline(_ name: FennyIconName, size: CGFloat = 12) -> Image {
        let key = "\(name.rawValue)@\(size)"
        if let cached = inlineCache[key] { return Image(nsImage: cached).renderingMode(.template) }
        let renderer = ImageRenderer(content: FennyIcon(name, size: size).foregroundStyle(Color.black))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage(size: NSSize(width: size, height: size))
        image.isTemplate = true
        inlineCache[key] = image
        return Image(nsImage: image).renderingMode(.template)
    }
}
