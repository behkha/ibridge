import CoreGraphics
import CoreText
import Foundation

/// "Glyph and colour" (design/mockups/F4-Features.html section 3): six glyphs by eight colours. CoreGraphics and CoreText
/// only: the app draws its previews with this file, and `tools/app-icons` renders the icon sets from the same file on a Mac.
struct AppIcon: Equatable, Hashable {
    enum Glyph: String, CaseIterable { case handset, bubble, link, bridge, keypad, ib }
    enum Colour: String, CaseIterable {
        case green, blue, ink, orange, pink, indigo, teal, white
        var rgb: UInt32 {
            switch self {
            case .green: 0x34C759
            case .blue: 0x1D5BD8
            case .ink: 0x0E1A2B
            case .orange: 0xF08A24
            case .pink: 0xE0457B
            case .indigo: 0x5E6AD2
            case .teal: 0x2E8C83
            case .white: 0xFFFFFF
            }
        }
        /// The glyph's colour on it: white, or ink on white.
        var ink: UInt32 { self == .white ? 0x0E1A2B : 0xFFFFFF }
    }

    var glyph: Glyph
    var colour: Colour

    /// The icon iBridge ships with: the link on the accent blue.
    static let standard = AppIcon(glyph: .link, colour: .blue)
    static let all: [AppIcon] = Glyph.allCases.flatMap { g in Colour.allCases.map { AppIcon(glyph: g, colour: $0) } }

    /// The asset catalog's icon set, and the name `setAlternateIconName` takes.
    var setName: String { "AppIcon-\(glyph.rawValue)-\(colour.rawValue)" }

    /// From iOS's `alternateIconName`; nil (the primary icon) is the standard one.
    init?(setName: String?) {
        guard let setName else { self = .standard; return }
        let parts = setName.split(separator: "-").map(String.init)
        guard parts.count == 3, parts[0] == "AppIcon", let g = Glyph(rawValue: parts[1]), let c = Colour(rawValue: parts[2]) else { return nil }
        self.init(glyph: g, colour: c)
    }

    init(glyph: Glyph, colour: Colour) {
        self.glyph = glyph
        self.colour = colour
    }

    /// The square, full bleed (iOS rounds the corners), in a context whose y axis points down. The glyph takes 58% of the side.
    func draw(in ctx: CGContext, side: CGFloat, background: Bool = true) {
        if background {
            ctx.setFillColor(Self.cg(colour.rgb))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        let box = side * 0.58
        ctx.saveGState()
        ctx.translateBy(x: (side - box) / 2, y: (side - box) / 2)
        ctx.scaleBy(x: box / 24, y: box / 24)
        Self.drawGlyph(glyph, in: ctx, color: Self.cg(colour.ink))
        ctx.restoreGState()
    }

    static func cg(_ rgb: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    /// The mockup's drawings on its 24 × 24 grid (`glyphs` in the mockup's script), as SVG path data.
    static func drawGlyph(_ g: Glyph, in ctx: CGContext, color: CGColor) {
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        switch g {
        case .handset:
            ctx.addPath(svg("M6.6 3.5l2.7.1 1.6 4-1.9 1.6c1 2.3 2.7 4 5 5l1.7-1.9 3.9 1.7v2.7c0 1.5-1.3 2.5-2.7 2.3C9.7 18 5.9 14.2 4.3 6.3 4 4.8 5.1 3.5 6.6 3.5z"))
            ctx.fillPath()
        case .bubble:
            let p = svg("M12 4c5 0 9 3.2 9 7.3s-4 7.3-9 7.3c-1 0-2-.1-2.9-.4L4.5 20l1-3.3C3.9 15.3 3 13.4 3 11.3 3 7.2 7 4 12 4z")
            ctx.addPath(p); ctx.fillPath()
            ctx.setLineWidth(1.8); ctx.setLineJoin(.miter)
            ctx.addPath(p); ctx.strokePath()
        case .link:
            ctx.fillEllipse(in: CGRect(x: 5.5 - 3.6, y: 12 - 3.6, width: 7.2, height: 7.2))
            ctx.fillEllipse(in: CGRect(x: 18.5 - 3.6, y: 12 - 3.6, width: 7.2, height: 7.2))
            ctx.setLineWidth(2.2); ctx.setLineCap(.butt)
            ctx.addPath(svg("M9 12h6")); ctx.strokePath()
        case .bridge:
            ctx.setLineWidth(2.2); ctx.setLineCap(.round); ctx.setLineJoin(.miter)
            ctx.addPath(svg("M3 17h18M5 17v-3M19 17v-3M5 14c2-6 12-6 14 0M9.5 17v-4.5M14.5 17v-4.5M12 17v-5.3"))
            ctx.strokePath()
        case .keypad:
            for y in [5.0, 12, 19] { for x in [5.0, 12, 19] { ctx.fillEllipse(in: CGRect(x: x - 2.2, y: y - 2.2, width: 4.4, height: 4.4)) } }
        case .ib:
            // "iB": the system font, bold, 13 on the grid, centred at x 12 on the baseline at y 17.
            let base = CTFontCreateUIFontForLanguage(.system, 13, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 13, nil)
            let font = CTFontCreateCopyWithSymbolicTraits(base, 13, nil, .traitBold, .traitBold) ?? base
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "iB", attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let path = CGMutablePath()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: n), points = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: n), &points)
                for i in 0..<n {
                    // CoreText draws y up: flip each glyph onto the y-down grid.
                    var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 12 - width / 2 + points[i].x, ty: 17)
                    if let gp = CTFontCreatePathForGlyph(font, glyphs[i], &t) { path.addPath(gp) }
                }
            }
            ctx.addPath(path); ctx.fillPath()
        }
    }

    /// SVG path data (M L H V C S Z, absolute and relative) as a CGPath.
    static func svg(_ d: String) -> CGPath {
        let p = CGMutablePath()
        var nums: [CGFloat] = [], cmd: Character = "M"
        var cur = CGPoint.zero, start = CGPoint.zero, lastCtrl: CGPoint?
        var i = d.startIndex
        func flush() {
            let rel = cmd.isLowercase
            var k = 0
            func pt(_ a: CGFloat, _ b: CGFloat) -> CGPoint { rel ? CGPoint(x: cur.x + a, y: cur.y + b) : CGPoint(x: a, y: b) }
            repeat {
                switch cmd.uppercased() {
                case "M":
                    guard k + 1 < nums.count else { return }
                    cur = pt(nums[k], nums[k + 1]); k += 2
                    p.move(to: cur); start = cur; lastCtrl = nil
                    cmd = rel ? "l" : "L" // pairs after a move are lines
                case "L":
                    guard k + 1 < nums.count else { return }
                    cur = pt(nums[k], nums[k + 1]); k += 2; p.addLine(to: cur); lastCtrl = nil
                case "H":
                    guard k < nums.count else { return }
                    cur = CGPoint(x: rel ? cur.x + nums[k] : nums[k], y: cur.y); k += 1; p.addLine(to: cur); lastCtrl = nil
                case "V":
                    guard k < nums.count else { return }
                    cur = CGPoint(x: cur.x, y: rel ? cur.y + nums[k] : nums[k]); k += 1; p.addLine(to: cur); lastCtrl = nil
                case "C":
                    guard k + 5 < nums.count else { return }
                    let c1 = pt(nums[k], nums[k + 1]), c2 = pt(nums[k + 2], nums[k + 3]), e = pt(nums[k + 4], nums[k + 5]); k += 6
                    p.addCurve(to: e, control1: c1, control2: c2); cur = e; lastCtrl = c2
                case "S":
                    guard k + 3 < nums.count else { return }
                    let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                    let c2 = pt(nums[k], nums[k + 1]), e = pt(nums[k + 2], nums[k + 3]); k += 4
                    p.addCurve(to: e, control1: c1, control2: c2); cur = e; lastCtrl = c2
                case "Z":
                    return // closed where the letter is read
                default: return
                }
            } while k < nums.count
        }
        while i < d.endIndex {
            let c = d[i]
            if c.isLetter {
                flush(); nums = []; cmd = c
                if c == "Z" || c == "z" { p.closeSubpath(); cur = start; lastCtrl = nil }
                i = d.index(after: i)
            } else if c == "-" || c == "." || c.isNumber {
                // A number: an optional sign, digits, one dot. "2.7.1" is 2.7 then .1; "4-1.9" is 4 then -1.9.
                var j = i, dot = false
                if d[j] == "-" { j = d.index(after: j) }
                while j < d.endIndex, d[j].isNumber || (d[j] == "." && !dot) { if d[j] == "." { dot = true }; j = d.index(after: j) }
                nums.append(CGFloat(Double(d[i..<j]) ?? 0)); i = j
            } else {
                i = d.index(after: i)
            }
        }
        flush()
        return p
    }
}
