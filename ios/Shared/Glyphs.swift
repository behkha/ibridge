import SwiftUI

// Drawn pieces the app and its widget share (ios/Shared is compiled into both targets).

/// Two dots joined by a line: solid when linked, broken and hollow when not.
struct LinkGlyph: View {
    var linked: Bool
    var color: Color

    var body: some View {
        Canvas { ctx, size in
            let y = size.height / 2
            if linked {
                ctx.fill(Path(ellipseIn: CGRect(x: 1, y: y - 4, width: 8, height: 8)), with: .color(color))
                ctx.fill(Path(ellipseIn: CGRect(x: 21, y: y - 4, width: 8, height: 8)), with: .color(color))
                ctx.stroke(Path { $0.move(to: .init(x: 9, y: y)); $0.addLine(to: .init(x: 21, y: y)) }, with: .color(color), lineWidth: 2)
            } else {
                let s = StrokeStyle(lineWidth: 2)
                ctx.stroke(Path(ellipseIn: CGRect(x: 1, y: y - 4, width: 8, height: 8)), with: .color(color), style: s)
                ctx.stroke(Path(ellipseIn: CGRect(x: 21, y: y - 4, width: 8, height: 8)), with: .color(color), style: s)
                ctx.stroke(Path { $0.move(to: .init(x: 9, y: y)); $0.addLine(to: .init(x: 13, y: y)) }, with: .color(color), style: s)
                ctx.stroke(Path { $0.move(to: .init(x: 17, y: y)); $0.addLine(to: .init(x: 21, y: y)) }, with: .color(color), style: s)
            }
        }
        .frame(width: 30, height: 12)
        .accessibilityHidden(true)
    }
}

/// A bar's filled part, from the leading edge (right in Persian).
struct ProgressFill: View {
    var value: Double
    var color: Color
    var round: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            UnevenRoundedRectangle(bottomTrailingRadius: round, topTrailingRadius: round).fill(color).frame(width: g.size.width * value)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHidden(true)
    }
}
/// A feed item's tinted circle: message, code, call in / out / missed, or out of reach. 36 pt on the Phone tab, 28 in the widget.
struct ActivityGlyph: View {
    var kind: ActivityKind
    var size: CGFloat

    var body: some View {
        Group {
            switch kind {
            case .code: Text(Fmt.digits("123")).font(.system(size: size * 0.36, weight: .bold))
            case .text: Image(systemName: "message.fill").font(.system(size: size * 0.44))
            case .away: Image(systemName: "exclamationmark.triangle").font(.system(size: size * 0.44, weight: .semibold))
            default: Image(systemName: "phone.fill").font(.system(size: size * 0.44))
            }
        }
        .foregroundStyle(tint)
        .frame(width: size, height: size)
        .background(fill, in: Circle())
        .accessibilityHidden(true)
    }

    private var fill: Color {
        switch kind {
        case .text: Color(hex: 0xE8EFFD)
        case .code: Palette.codeBg
        case .callIn: Palette.linkedBg
        case .callOut: Palette.field
        case .missed: Color(hex: 0xFDE8EB)
        case .away: Palette.awayBg
        }
    }

    private var tint: Color {
        switch kind {
        case .text, .code: Palette.accent
        case .callIn: Palette.linked
        case .callOut: Palette.caption
        case .missed: Palette.missed
        case .away: Palette.away
        }
    }
}
