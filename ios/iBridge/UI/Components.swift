import SwiftUI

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

/// Top-right status: green with the phone's name when linked, grey "Out of reach" when not.
struct LinkPill: View {
    @Environment(Store.self) private var store
    var onTap: () -> Void
    @State private var play: PillPlay?
    @State private var width: CGFloat = 0
    @State private var frame = CGRect.zero
    @State private var shown = false
    @Environment(\.pillOpens) private var opens

    var body: some View {
        Button {
            Motion.shared.tapped(frame)
            onTap()
        } label: {
            Group {
                if let play { PillPlayView(play: play, to: PillLabel.words(.linked, store), target: width) } else { PillLabel() }
            }
            .background { PillLabel().fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 } }
        }
        .buttonStyle(.plain)
        .opacity(Motion.shared.pill == nil ? 1 : 0) // it is the card now
        .allowsHitTesting(opens)
        .accessibilityRemoveTraits(opens ? [] : .isButton)
        .accessibilityLabel(label)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onAppear {
            shown = true
            if Demo.scenario()?.name == "messages-link" {
                play = PillPlay(from: PillLabel.words(.outOfReach(since: .now), store), width: 130, start: .now, linked: .now.addingTimeInterval(PillPlay.shortest))
            }
        }
        .onDisappear { shown = false; play = nil }
        .onChange(of: store.link) { old, new in linkChanged(old, new) }
        .task(id: play) {
            guard let play, let done = play.linked, Motion.frozen == nil else { return }
            try? await Task.sleep(for: .seconds(done.timeIntervalSinceNow + PillPlay.tail))
            if !Task.isCancelled { self.play = nil }
        }
    }

    /// "Dots to name": the old words drop, dots wave while the phones connect, the name springs in. Never shorter than the
    /// reference, so a relink that is over at once still plays it whole.
    private func linkChanged(_ old: LinkState, _ new: LinkState) {
        guard shown, Motion.active, !Motion.calm, Motion.frozen == nil else { play = nil; return }
        switch new {
        case .connecting:
            play = PillPlay(from: PillLabel.words(old, store), linkedFrom: old == .linked, width: width, start: .now)
        case .linked where old != .unpaired:
            var p = play ?? PillPlay(from: PillLabel.words(old, store), width: width, start: .now)
            p.linked = max(p.start.addingTimeInterval(PillPlay.shortest), Date().addingTimeInterval(0.27))
            play = p
        default:
            play = nil
        }
    }

    private var label: String {
        switch store.link {
        case .linked where store.syncProgress != nil:
            store.syncPaused ? String(localized: "Paused \(Fmt.percent(store.syncProgress ?? 0))") : String(localized: "Syncing \(Fmt.percent(store.syncProgress ?? 0))")
        case .linked: String(localized: "Linked to \(store.peerName), encrypted")
        case .outOfReach: String(localized: "\(store.peerName) out of reach")
        case .connecting: String(localized: "Connecting to \(store.peerName)")
        case .unpaired: String(localized: "Pair with your Android phone")
        }
    }
}

private struct PillOpensKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var pillOpens: Bool {
        get { self[PillOpensKey.self] }
        set { self[PillOpensKey.self] = newValue }
    }
}

/// The pill at rest.
struct PillLabel: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            switch store.link {
            case .linked:
                LinkGlyph(linked: true, color: Palette.linked)
                if store.syncProgress != nil {
                    RollText(text: Self.words(.linked, store))
                } else {
                    Text(store.peerName).environment(\.layoutDirection, .leftToRight)
                }
            case .outOfReach, .connecting:
                LinkGlyph(linked: false, color: Palette.secondary)
                Text(Self.words(store.link, store))
            case .unpaired:
                Text("Pair")
            }
        }
        .font(.app(14, .semibold))
        .foregroundStyle(foreground)
        .padding(.leading, 10).padding(.trailing, 12)
        .frame(height: 32)
        .background(alignment: .leading) {
            if let p = store.syncProgress, store.link != .unpaired {
                ProgressFill(value: p, color: store.link == .linked ? Palette.linkedFill : Palette.awayFill)
                    .animation(.linear(duration: 0.3), value: p)
            }
        }
        .background(background)
        .clipShape(Capsule())
        .animation(Motion.active ? .easeInOut(duration: 0.2) : nil, value: store.link)
    }

    static func words(_ link: LinkState, _ store: Store) -> String {
        switch link {
        case .linked:
            guard let p = store.syncProgress else { return store.peerName }
            return store.syncPaused ? String(localized: "Paused \(Fmt.percent(p))") : String(localized: "Syncing \(Fmt.percent(p))")
        case .outOfReach: return String(localized: "Out of reach")
        case .connecting: return String(localized: "Connecting")
        case .unpaired: return String(localized: "Pair")
        }
    }

    private var foreground: Color {
        switch store.link {
        case .linked: Palette.linkedInk
        case .unpaired: .white
        default: Palette.pillOff
        }
    }

    private var background: Color {
        switch store.link {
        case .linked: Palette.linkedBg
        case .unpaired: Palette.fill
        default: Palette.field
        }
    }
}

struct PillPlay: Equatable {
    var from: String
    var linkedFrom = false
    var width: CGFloat
    var start: Date
    /// When the name may spring in; nil while the phones still connect.
    var linked: Date?

    static let shortest = 2.033
    /// After that moment: the letters wait 0.75 and come in over 0.34.
    static let tail = 1.1
}

private struct PillPlayView: View {
    @Environment(Store.self) private var store
    var play: PillPlay
    var to: String
    var target: CGFloat

    var body: some View {
        let end = play.linked?.timeIntervalSince(play.start)
        // Nothing repeats during a relayed call: the dots stand.
        Clip(start: end == nil && store.inCall ? nil : play.start, length: end.map { $0 + PillPlay.tail } ?? .infinity) { t in
            let green = end.map { t >= $0 } ?? false
            let narrow = play.width * 0.79
            let w = green ? narrow + (target - narrow) * Table.at(t - (end ?? 0), Table.spring, 0.267) / 100
                : play.width + (narrow - play.width) * Table.at(t, Table.shrink, 0.333) / 100
            ZStack {
                if t < 0.4 { old(t) }
                if !green { dots(t, end) } else { new(t - (end ?? 0)) }
            }
            .font(.app(14, .semibold))
            .foregroundStyle(green ? Palette.linkedInk : Palette.pillOff)
            .frame(width: max(w, 32), height: 32)
            .background(green ? Palette.linkedBg : Palette.field)
            .clipShape(Capsule())
        }
    }

    private func old(_ t: Double) -> some View {
        HStack(spacing: 8) {
            let p = t / 0.09
            LinkGlyph(linked: play.linkedFrom, color: Palette.secondary).opacity(max(0, 1 - p)).offset(y: 12 * p)
            Letters(text: play.from) { i, n in
                let p = Table.ramp(t, Double(i + 1) * 0.14 / Double(n), Double(i + 1) * 0.14 / Double(n) + 0.09)
                return (1 - p, 12 * p)
            }
        }
    }

    private func dots(_ t: Double, _ end: Double?) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                let hop = end.map { Table.ramp(t, $0 - 0.263, $0) } ?? 0
                let up: Double = hop > 0 ? (hop < 0.45 ? -6.8 * hop / 0.45 : -6.8 + 20.8 * (hop - 0.45) / 0.55) : wave(t - Double(i) * 0.1, end)
                Circle().frame(width: 7, height: 7).offset(y: up)
                    .opacity(hop > 0.45 ? 1 - (hop - 0.45) / 0.55 : Table.ramp(t, 0.27, 0.5))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    /// One dot's way up and back, every 0.77 s from 1.0, as long as a whole one fits before the hop.
    private func wave(_ t: Double, _ end: Double?) -> Double {
        guard t >= 1, t.isFinite else { return 0 }
        let n = ((t - 1) / 0.77).rounded(.down)
        if let end, 1 + n * 0.77 + 0.67 > end - 0.26 { return 0 }
        let s = t - 1 - n * 0.77
        return s < 0.47 ? -9 * Table.at(s, Table.hop, 0.47) / 100 : 0
    }

    private func new(_ t: Double) -> some View {
        HStack(spacing: 8) {
            LinkGlyph(linked: true, color: Palette.linked).opacity(Table.ramp(t, 0.75, 0.88))
            Letters(text: to) { i, n in (Table.ramp(t, 0.75 + Double(i + 1) * 0.21 / Double(n), 0.88 + Double(i + 1) * 0.21 / Double(n)), 0) }
        }
        .padding(.leading, 10).padding(.trailing, 12)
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

/// The shared tab header: pill on top, large title, then whatever the tab adds.
struct TabHeader<Extra: View>: View {
    var title: LocalizedStringKey
    var onPill: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Spacer(); LinkPill(onTap: onPill) }
            Text(title)
                .font(.app(Font.isPersian ? 32 : 34, .bold))
                .foregroundStyle(Palette.ink)
            extra
            CallStrip()
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary).font(.system(size: 15, weight: .semibold))
            TextField("", text: $text, prompt: Text("Search").foregroundStyle(Palette.secondary))
                .accessibilityLabel("Search")
                .font(.app(Font.isPersian ? 16 : 17))
                .foregroundStyle(Palette.ink)
        }
        .padding(.horizontal, 8)
        .frame(height: Font.isPersian ? 38 : 36)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Newest one-time code, on top of Messages.
struct CodeCard: View {
    var code: OneTimeCode
    @State private var copied: Date?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Code from \(Fmt.digits(code.from)), \(age)")
                    .font(.app(13)).foregroundStyle(Palette.caption)
                Text(Fmt.code(code.code))
                    .font(.app(32, .bold)).tracking(3).monospacedDigit()
                    .foregroundStyle(Palette.ink)
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .leading) // leading = right edge in Persian
            }
            Button {
                UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: code.code]],
                                              options: [.expirationDate: Date().addingTimeInterval(120)])
                if copied == nil { copied = .now }
            } label: {
                CopyLabel(copied: copied)
            }
            .accessibilityLabel(copied == nil ? "Copy" : "Copied")
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, Font.isPersian ? 12 : 14)
        .background(Palette.codeBg, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
    }

    private var age: String {
        let s = Date().timeIntervalSince(code.ts)
        return s < 60 ? String(localized: "just now") : code.ts.formatted(.relative(presentation: .named))
    }
}

/// Copy's letters drop, the button narrows and springs out, Copied comes in.
private struct CopyLabel: View {
    var copied: Date?
    @State private var narrow: CGFloat = 0
    @State private var wide: CGFloat = 0

    var body: some View {
        let old = String(localized: "Copy"), new = String(localized: "Copied")
        Group {
            if copied == nil {
                Text(old).padding(.horizontal, 18)
            } else {
                Clip(start: copied, length: 1) { t in
                    let low = narrow * 0.79
                    ZStack {
                        if t < 0.4 {
                            Letters(text: old) { i, _ in
                                let p = Table.ramp(t, Double(i) * 0.03, Double(i) * 0.03 + 0.09)
                                return (1 - p, 14 * p)
                            }
                        } else {
                            Letters(text: new) { i, n in (Table.ramp(t, 0.56 + Double(i) * 0.3 / Double(n), 0.67 + Double(i) * 0.3 / Double(n)), 0) }
                        }
                    }
                    .frame(width: max(t < 0.4 ? narrow + (low - narrow) * Table.at(t, Table.shrink, 0.267) / 100
                                          : low + (wide - low) * Table.at(t - 0.4, Table.spring, 0.267) / 100, 1))
                }
            }
        }
        .font(.app(16, .semibold)).foregroundStyle(.white).lineLimit(1)
        .animation(Motion.calm ? .easeInOut(duration: 0.2) : nil, value: copied)
        .frame(height: 40)
        .background(Palette.fill, in: Capsule())
        .clipShape(Capsule())
        .background { measure(old) { narrow = $0 }; measure(new) { wide = $0 } }
    }

    private func measure(_ s: String, _ set: @escaping (CGFloat) -> Void) -> some View {
        Text(s).font(.app(16, .semibold)).padding(.horizontal, 18).fixedSize().hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { set($0) }
    }
}

/// Orange strip, shown only while the Android phone is out of reach.
struct OutOfReachStrip: View {
    var name: String
    var since: Date
    var message: LocalizedStringKey

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            FallingDots(scale: 0.42)
            Text(message).font(.app(15)).foregroundStyle(Palette.awayInk).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Palette.awayBg, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }
}

/// Accent capsule whose disabled state is one 40% fade (a plain style dims the label a second time).
struct FilledButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .compositingGroup() // fade the button as one layer, not the label and fill separately
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

struct Avatar: View {
    var title: String
    var tint: Color
    var size: CGFloat = 48
    var image: UIImage?

    var body: some View {
        let initials = Fmt.initials(title)
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if initials.isEmpty {
                Image(systemName: "person.fill").font(.system(size: size * 0.42))
            } else {
                Text(initials).font(.app(size < 40 ? 15 : 18, .semibold))
            }
        }
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint)
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

extension Store {
    func tintColor(for addr: String, title: String) -> Color {
        if title.allSatisfy({ $0.isNumber || $0 == "+" || $0 == " " }) { return Palette.numberTint }
        // Read-only here: views must not write to the store. Colours are assigned when a text arrives.
        let digits = String(addr.filter(\.isNumber).suffix(9))
        let i = tints[addr]
            ?? (digits.count >= 6 ? tints.first { $0.key.filter(\.isNumber).hasSuffix(digits) }?.value : nil)
            ?? digits.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return Palette.tints[i % Palette.tints.count]
    }
}

extension View {
    /// The question before Unlink, the same in Settings and on the pairing screen.
    /// [pairing]: another phone follows at once, and the goodbye to an absent one is given up then.
    func unlinkDialog(_ shown: Binding<Bool>, store: Store, pairing: Bool = false, unlink: @escaping () -> Void) -> some View {
        confirmationDialog("Unlink \(store.peerName)?", isPresented: shown, titleVisibility: .visible) {
            Button("Unlink", role: .destructive, action: unlink)
        } message: {
            if store.link == .linked || pairing {
                Text("This iPhone stops getting texts and calls until you pair again.")
            } else {
                Text("This iPhone stops getting texts and calls until you pair again. \(Fmt.isolate(store.peerName)) hears of it when it’s back in reach.")
            }
        }
    }
}
