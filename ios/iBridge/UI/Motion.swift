import SwiftUI
import UIKit

// Approved motion (design/mockups/M8-MotionTheme.html; contract: docs/notes/motion-theme.md). The tables are percent of
// travel at equal steps, sampled from the reference videos, and are played as they are.

enum Table {
    static let collapse: [Double] = [0, 6, 18, 32, 47, 60, 70, 78, 84, 90, 93, 96, 98, 99, 100]
    static let collapseHeight: [Double] = [40, 40, 38, 35, 32, 30, 30, 28, 26, 26, 26, 26, 24, 24, 23]
    static let grow: [Double] = [24, 26, 26, 28, 30, 32, 36, 40, 42, 46, 48, 50, 52]
    static let settle: [Double] = [52, 51, 50, 50, 48, 48]
    /// Darkness left to appear.
    static let words: [Double] = [214, 155, 133, 90, 63, 53, 37, 30, 23, 18, 14, 11, 8, 6, 4, 3, 2, 1, 0]
    static let cardWidth: [Double] = [0, 10, 29, 45, 62, 74, 82, 85, 90, 95, 97, 98, 100]
    static let cardHeight: [Double] = [0, 30, 41, 47, 55, 64, 72, 81, 89, 92, 94, 97, 100] // known at 30, 47, 130 and 215 ms
    static let dim: [Double] = [0, 17, 34, 52, 64, 78, 82, 89, 96, 98, 99, 100]
    static let cardClose: [Double] = [0, 8, 26, 44, 60, 72, 82, 89, 94, 97, 100]
    static let undim: [Double] = [0, 2, 5, 9, 10, 17, 32, 48, 64, 80, 96, 100]
    static let fly: [Double] = [0, 1, 1, 6, 15, 30, 38, 60, 69, 73, 82, 86, 92, 94, 98, 99, 100]
    static let push: [Double] = [0, 7, 20, 41, 54, 67, 79, 85, 90, 95, 97, 99, 100]
    static let enter: [Double] = [0, 23, 42, 63, 74, 85, 91, 94, 98, 100]
    static let shrink: [Double] = [0, 31, 74, 91, 97, 100]
    static let spring: [Double] = [0, 69, 117, 103, 100]
    static let hop: [Double] = [0, 45, 88, 100, 94, 42, 15, 0]
    static let rollIn: [Double] = [-2.3, -6.7, -4.8, -3, -3.5, -4.7, -4.8, -4.2, -2.4, -1, 0.1, 0.9, 1.5, 2, 2, 2, 2.1, 0.6, 0]
    static let line: [Double] = [0, 2, 6, 10, 14, 21, 33, 54, 73, 83, 92, 100]
    static let title: [Double] = [0, 3, 8, 22, 43, 59, 70, 78, 84, 86, 92, 92, 95, 97, 97, 100]
    static let thumb: [Double] = [0, 8, 26, 47, 62, 73, 79, 85, 90, 92, 95, 97, 99, 100]

    /// The table's value `t` seconds into its `duration`.
    static func at(_ t: Double, _ table: [Double], _ duration: Double) -> Double {
        let x = min(max(t / duration, 0), 1) * Double(table.count - 1)
        let i = min(Int(x), table.count - 2)
        return table[i] + (table[i + 1] - table[i]) * (x - Double(i))
    }

    /// 0 to 1 between two moments.
    static func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double { min(max((t - from) / (to - from), 0), 1) }
}

private struct TableAnimation: CustomAnimation {
    var table: [Double]
    var duration: Double

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < duration else { return nil }
        return value.scaled(by: Table.at(time, table, duration) / 100)
    }
}

extension Animation {
    static func table(_ table: [Double], _ duration: Double) -> Animation { Animation(TableAnimation(table: table, duration: duration)) }
}

/// What several screens move together: the six dots, the orange strip, the card under the pill, a row on its way to its page.
@MainActor @Observable
final class Motion {
    static let shared = Motion()

    /// When the dots last started to fall, and to form the ring.
    private(set) var fall: Date?
    private(set) var rise: Date?
    /// Out of reach since; stays until the ring has formed.
    private(set) var awaySince: Date?
    /// The pill the phone card opens from.
    var pill: CGRect?
    /// The call strip that was tapped, for the zoom.
    var callSource: UUID?

    /// Not on screen since it was last open.
    @ObservationIgnored private var away = true
    @ObservationIgnored private var pillFrame: CGRect?
    /// Hiding an iPhone SE's status bar would move the page up under the card.
    static var hidesStatusBar: Bool { (Appearance.windows.first?.safeAreaInsets.top ?? 0) > 20 }

    @ObservationIgnored private var leave: Task<Void, Never>?

    static var calm: Bool { UIAccessibility.isReduceMotionEnabled }
    static var active: Bool { UIApplication.shared.applicationState == .active }
    /// `-motionAt 0.4`: every clip stands at that second, for CI screenshots.
    static let frozen: Double? = UserDefaults.standard.object(forKey: "motionAt") == nil ? nil : UserDefaults.standard.double(forKey: "motionAt")

    static func run(_ animation: Animation, _ change: () -> Void) {
        if !active || (frozen != nil) {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t, change)
        } else {
            withAnimation(calm ? .easeInOut(duration: 0.2) : animation, change)
        }
    }

    func tapped(_ frame: CGRect) { pillFrame = frame }
    func openCard(demo: Bool = false) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        pill = pillFrame ?? (demo ? CGRect(x: 280, y: 68, width: 106, height: 32) : nil)
    }

    func link(_ old: LinkState, _ new: LinkState, inCall: Bool) {
        if case .outOfReach(let since) = new {
            leave?.cancel()
            if case .outOfReach = old {} else { drop(inCall: inCall) }
            rise = nil
            Motion.run(.table(Table.push, 0.4)) { awaySince = since }
        } else if awaySince != nil, new == .linked, Motion.active, !Motion.calm {
            rise = .now
            leave = Task {
                try? await Task.sleep(for: .seconds(0.6))
                guard !Task.isCancelled else { return }
                Motion.run(.table(Table.push, 0.4)) { awaySince = nil }
            }
        } else {
            leave?.cancel()
            // Unlinked: the strip's name is gone with the phone, so it does not linger.
            if new == .unpaired { awaySince = nil } else { Motion.run(.table(Table.push, 0.4)) { awaySince = nil } }
        }
    }

    /// iBridge opens, or comes back: what happened meanwhile is simply there. Not after a glance at Control Center.
    func opened(_ link: LinkState, inCall: Bool, active: Bool) {
        guard away else { return }
        leave?.cancel()
        rise = nil
        if case .outOfReach(let since) = link { awaySince = since } else { awaySince = nil }
        guard active else { return }
        away = false
        if awaySince != nil { drop(inCall: inCall) }
    }

    func stop() {
        away = true
        fall = nil
        rise = nil
        pill = nil
    }

    private func drop(inCall: Bool) { fall = Motion.active && !Motion.calm && !inCall ? .now : nil }
}

/// Draws `content` as a function of the seconds since `start`; at rest (`length`) before, after, in the background and
/// under Reduce Motion.
struct Clip<Content: View>: View {
    var start: Date?
    var length: Double
    @ViewBuilder var content: (Double) -> Content
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var over: Date?

    var body: some View {
        if let frozen = Motion.frozen {
            content(min(frozen, length))
        } else {
            let running = start != nil && start != over && scenePhase == .active && !calm
            TimelineView(.animation(paused: !running)) { t in
                content(running ? min(max(t.date.timeIntervalSince(start ?? t.date), 0), length) : length)
            }
            .task(id: start) {
                guard let start, length.isFinite else { return }
                try? await Task.sleep(for: .seconds(max(0, length - Date().timeIntervalSince(start)) + 0.02))
                if !Task.isCancelled { over = start }
            }
        }
    }
}

// MARK: the six dots

/// Six dots that form a ring and fall into a heap while the phone is out of reach; the ring again once it is back.
struct FallingDots: View {
    @Environment(Store.self) private var store
    var scale: CGFloat = 0.5
    var color = Palette.away
    /// Plays only the fall, from this moment (Unlink).
    var leaving: Date?
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let m = Motion.shared
        Group {
            if let leaving {
                Clip(start: leaving, length: 0.63) { t in dots(at: t + 0.77) }
            } else if store.link == .linked {
                Clip(start: m.rise, length: 0.6) { t in dots(at: t) }
            } else {
                Clip(start: m.fall, length: 2.8) { t in dots(at: t) }
            }
        }
        .frame(width: 79 * scale, height: 57 * scale)
        .accessibilityHidden(true)
    }

    private func dots(at t: Double) -> some View {
        Canvas { ctx, _ in
            for i in 0..<6 {
                let p = Self.place(i, t)
                ctx.fill(Path(ellipseIn: CGRect(x: (p.x - 337) * scale, y: (p.y - 444) * scale, width: 13.5 * scale, height: 13.5 * scale)), with: .color(color))
            }
        }
        .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
    }

    private static func place(_ i: Int, _ t: Double) -> CGPoint {
        let ms = t * 1000
        let k = path.firstIndex { $0[0] >= ms } ?? path.count - 1
        let b = path[k], a = path[max(k - 1, 0)]
        let f = b[0] > a[0] ? (ms - a[0]) / (b[0] - a[0]) : 1
        let x = 1 + 2 * i
        return CGPoint(x: a[x] + (b[x] - a[x]) * f, y: a[x + 1] + (b[x + 1] - a[x + 1]) * f)
    }

    // ms, then x and y of: top left, bottom left, top, bottom, top right, bottom right.
    private static let path: [[Double]] = [
        [0, 347, 475, 338, 487, 370, 475, 360, 487, 400, 487, 375, 487], [67, 344, 469, 339, 487, 370, 475, 360, 487, 398, 486, 375, 487],
        [133, 344, 461, 341, 487, 365, 473, 360, 487, 393, 486, 375, 487], [200, 344, 457, 343, 487, 360, 466, 360, 487, 385, 472, 375, 487],
        [267, 344, 455, 344, 478, 360, 450, 360, 486, 375, 471, 375, 486], [333, 344, 454, 344, 473, 360, 445, 360, 487, 375, 461, 375, 485],
        [400, 344, 453, 344, 472, 360, 444, 360, 484, 375, 458, 375, 487], [467, 344, 453, 344, 471, 360, 444, 360, 481, 375, 455, 375, 478],
        [567, 344, 453, 344, 471, 360, 444, 360, 480, 375, 454, 375, 472], [600, 344, 453, 344, 471, 360, 444, 360, 480, 375, 453.5, 375, 471],
        [770, 344, 453, 344, 471, 360, 444, 360, 480, 375, 453.5, 375, 471], [833, 344, 453, 344, 471, 360, 444, 360, 482, 375, 456, 375, 482],
        [900, 344, 454, 344, 472, 360, 445, 360, 487, 375, 460, 375, 485], [967, 344, 455, 344, 476, 360, 448, 360, 486, 379, 465, 375, 486],
        [1033, 344, 457, 344, 487, 360, 460, 360, 487, 382, 471, 375, 487], [1100, 344, 460, 341, 487, 363, 473, 360, 487, 391, 487, 375, 487],
        [1167, 344, 466, 339, 487, 368, 474, 360, 487, 397, 486, 375, 487], [1233, 346, 475, 338, 487, 367, 475, 360, 487, 400, 487, 375, 487],
        [1400, 349, 477, 337, 487, 369, 475, 360, 487, 402, 487, 375, 487], [2800, 349, 477, 337, 487, 369, 475, 360, 487, 402, 487, 375, 487],
    ]
}

// MARK: a shape that becomes a tick

/// The code's boxes (or the reticle) as one solid shape: it shrinks to a dot, grows into a circle and draws the tick.
struct DotTick: View {
    var t: Double
    var size: CGSize
    var radius: CGFloat = 12

    static let length = 0.95

    var body: some View {
        let k: CGFloat = 1.42
        let dot = 24 * k
        let s: CGSize = {
            if t < 0.233 {
                let h = (Table.at(t, Table.collapseHeight, 0.233) - 23) / 17
                return CGSize(width: size.width + (dot - size.width) * Table.at(t, Table.collapse, 0.233) / 100, height: dot + (size.height - dot) * max(0, h))
            }
            let d = t < 0.317 ? 24 : t < 0.533 ? Table.at(t - 0.317, Table.grow, 0.216) : t < 0.667 ? 52 : Table.at(t - 0.667, Table.settle, 0.116)
            return CGSize(width: d * k, height: d * k)
        }()
        ZStack {
            RoundedRectangle(cornerRadius: min(radius + (t / 0.09) * s.height / 2, min(s.width, s.height) / 2)).fill(Palette.strip)
                .frame(width: s.width, height: s.height)
            TickShape().trim(from: 0, to: t < 0.55 ? Table.ramp(t, 0.32, 0.55) * 0.34 : 0.34 + Table.ramp(t, 0.55, 0.72) * 0.66)
                .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                .frame(width: 28, height: 22)
                .environment(\.layoutDirection, .leftToRight)
        }
        .frame(width: size.width, height: size.height)
    }
}

struct TickShape: Shape {
    func path(in r: CGRect) -> Path {
        Path {
            $0.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.55))
            $0.addLine(to: CGPoint(x: r.minX + r.width * 0.34, y: r.maxY))
            $0.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
    }
}

// MARK: words that drop and come in

/// A word's letters, one by one; a right-to-left word's letters join, so it stays whole.
struct Letters: View {
    var text: String
    /// Letter number → how it is drawn.
    var draw: (Int, Int) -> (opacity: Double, y: CGFloat)

    static func parts(_ s: String) -> [String] {
        guard Fmt.isRTL(s) else { return s.map(String.init) }
        return s.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { $0.offset == 0 ? String($0.element) : " " + $0.element }
    }

    var body: some View {
        let parts = Self.parts(text)
        HStack(spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                let d = draw(i, parts.count)
                Text(p).opacity(d.opacity).offset(y: d.y)
            }
        }
        .lineLimit(1).fixedSize()
        .environment(\.layoutDirection, Fmt.isRTL(text) ? .rightToLeft : .leftToRight)
    }
}

/// A number whose changed digits roll.
struct RollText: View {
    var text: String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.runs(text).enumerated()), id: \.offset) { _, run in
                if run.digits {
                    HStack(spacing: 0) {
                        // Counted from the last digit: 9 → 10 rolls the 9, and the 1 comes in.
                        let n = run.text.count
                        ForEach(run.text.enumerated().map { Digit(id: n - $0, text: String($1)) }) { RollDigit(text: $0.text) }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                } else {
                    Text(run.text)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private struct Digit: Identifiable { var id: Int; var text: String }

    private static func runs(_ s: String) -> [(text: String, digits: Bool)] {
        var out: [(text: String, digits: Bool)] = []
        for c in s {
            // Alone and unbreakable: a right-to-left run drops a space at its end.
            if c == " " { out.append(("\u{00A0}", false)); continue }
            let d = c.isNumber || "%٪٫٬.,".contains(c)
            if let last = out.last, last.digits == d, last.text != "\u{00A0}" { out[out.count - 1].text.append(c) } else { out.append((String(c), d)) }
        }
        return out
    }
}

private struct RollDigit: View {
    var text: String
    @State private var old: String?
    @State private var start: Date?

    var body: some View {
        Text(text).opacity(start == nil ? 1 : 0).overlay {
            if start != nil { Clip(start: start, length: 0.5) { t in
                ZStack {
                    if let old, t < 0.15 {
                        let p = t / 0.15
                        Text(old).opacity(1 - p).offset(y: 9 * p).blur(radius: 1.5 * p)
                    }
                    let i = t / 0.0278
                    Text(text)
                        .opacity(Table.ramp(i, 3, 11))
                        .offset(y: i < 6 ? -8 * (1 - i / 8) : Table.at(t, Table.rollIn, 0.5) * 0.4)
                        .blur(radius: max(0, 2 * (1 - i / 13)))
                }
                .fixedSize()
            } }
        }
        .onChange(of: text) { was, _ in
            old = was
            start = Motion.active && !Motion.calm ? .now : nil
        }
    }
}

// MARK: lists

/// What a list's last change did to its rows.
struct ListMoves: Equatable {
    struct Key: Equatable { var id: String; var last: String }

    var at = Date.distantPast
    var shift: [String: Int] = [:]
    var fresh: Set<String> = []

    /// Rows that went up with something new in them, or were not there, are fresh; the rest slide by their rows.
    static func between(_ old: [Key], _ new: [Key]) -> ListMoves? {
        guard !old.isEmpty, old != new else { return nil }
        let was = Dictionary(old.enumerated().map { ($1.id, (i: $0, last: $1.last)) }, uniquingKeysWith: { a, _ in a })
        var m = ListMoves(at: .now)
        for (i, k) in new.enumerated() {
            if let o = was[k.id] {
                if i < o.i, k.last != o.last { m.fresh.insert(k.id) } else if i != o.i { m.shift[k.id] = i - o.i }
            } else {
                m.fresh.insert(k.id)
            }
        }
        return m.fresh.count <= 3 ? m : nil // a long sync is not news
    }
}

struct PushedRow: ViewModifier {
    var id: String
    var moves: ListMoves
    @State private var height: CGFloat = 0
    @State private var y: CGFloat = 0
    @State private var seen: Double = 1
    @State private var played = Date.distantPast

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .offset(y: y)
            .opacity(seen)
            .onChange(of: moves) { play() }
            .onAppear { if moves.fresh.contains(id), Date().timeIntervalSince(moves.at) < 0.4 { play() } }
    }

    private func play() {
        guard played != moves.at, Motion.active, Motion.frozen == nil else { return }
        played = moves.at
        if moves.fresh.contains(id) {
            seen = 0
            if Motion.calm { withAnimation(.easeInOut(duration: 0.2)) { seen = 1 }; return }
            y = -27
            withAnimation(.table([0, 40, 70, 100], 0.3)) { seen = 1 }
            withAnimation(.table(Table.enter, 0.3).delay(0.1)) { y = 0 }
        } else if let n = moves.shift[id], !Motion.calm {
            y = -height * CGFloat(min(max(n, -3), 3))
            withAnimation(.table(Table.push, 0.4)) { y = 0 }
        }
    }
}

/// A text that arrives while its conversation is open.
struct RisingBubble: ViewModifier {
    var fresh: Bool
    var delay: Double
    var risen: () -> Void
    @State private var here = false

    func body(content: Content) -> some View {
        content
            .opacity(here || !fresh ? 1 : 0)
            .offset(y: here || !fresh ? 0 : 12)
            .onAppear {
                guard fresh, !here else { return }
                Motion.run(.easeOut(duration: 0.47).delay(delay)) { here = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.5, execute: risen)
            }
    }
}

// MARK: the call strip's zoom

extension View {
    @ViewBuilder func zoomSource(_ id: UUID, _ space: Namespace.ID?) -> some View {
        if #available(iOS 18, *), let space { matchedTransitionSource(id: id, in: space) } else { self }
    }

    /// From the strip that was tapped; a call that opens by itself comes up as a cover.
    @ViewBuilder func zoom(from id: UUID?, _ space: Namespace.ID) -> some View {
        if #available(iOS 18, *), let id { navigationTransition(.zoom(sourceID: id, in: space)) } else { self }
    }
}

private struct CallSpaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues {
    var callSpace: Namespace.ID? {
        get { self[CallSpaceKey.self] }
        set { self[CallSpaceKey.self] = newValue }
    }
}
