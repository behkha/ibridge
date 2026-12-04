import AVKit
import SwiftUI

// Approved "Phone look" and "Green strip" (design/mockups/P4-CallScreen.html). iOS opens its own call screen only for
// incoming calls; for a call placed in the app, the app shows one.

private extension Store {
    func callName(_ c: ActiveCall) -> String { contactName(for: c.addr) ?? c.name ?? Fmt.ltr(Fmt.phone(c.addr)) }
}

/// "Calling…", the time once connected, or "Call failed".
private struct CallStatus: View {
    var call: ActiveCall

    var body: some View {
        switch call.phase {
        case .failed: Text("Call failed")
        case .calling: Text(call.outgoing ? "Calling…" : "Connecting")
        case .active:
            let since = call.since ?? .now
            TimelineView(.periodic(from: since, by: 1)) { t in
                Text(Self.clock(Int(max(0, t.date.timeIntervalSince(since))))).tabularDigits()
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private static func clock(_ s: Int) -> String {
        Fmt.digits(s < 3600 ? String(format: "%02d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
    }
}

/// The way back to a call whose screen is put away. Draws nothing without one.
struct CallStrip: View {
    @Environment(Store.self) private var store
    @Environment(\.callSpace) private var space
    @State private var id = UUID()

    var body: some View {
        if let c = store.activeCall {
            Button {
                Motion.shared.callSource = id
                store.callShown = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "phone.fill").font(.system(size: 16)).accessibilityHidden(true)
                    Text(store.callName(c)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    CallStatus(call: c)
                }
                .font(.app(16, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 44)
                .background(Palette.strip, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .zoomSource(id, space)
            .accessibilityHint("Opens the call screen")
        }
    }
}

struct CallScreen: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var call: ActiveCall
    @State private var keypad = false
    @State private var speaker = false
    @State private var picker = RoutePicker()

    private var failed: Bool { call.phase == .failed }

    var body: some View {
        GeometryReader { g in
            let small = g.size.height < 700 // iPhone SE
            let side: CGFloat = small ? 66 : 78
            VStack(spacing: 0) {
                Button { store.callShown = false } label: {
                    Image(systemName: "chevron.down").font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44).background(.white.opacity(0.18), in: Circle())
                }
                .accessibilityLabel("Hide call")
                .opacity(failed ? 0 : 1).disabled(failed)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                Text(store.callName(call)).font(.app(34, .medium))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                    .padding(.horizontal, 24).padding(.top, small ? 0 : 46)
                CallStatus(call: call).font(.app(17)).foregroundStyle(.white.opacity(0.85)).padding(.top, 6)
                Spacer(minLength: 8)
                if !failed {
                    if keypad { tones(side, small) } else { controls(side) }
                }
                ZStack {
                    key("end", "phone.down.fill", side, fill: Palette.end) { central?.calls.hangUp() }
                        .disabled(failed)
                    if keypad, !failed {
                        Button { keypad = false } label: { Text("Hide").font(.app(17)).frame(minWidth: 60, minHeight: 44).contentShape(Rectangle()) }
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 24)
                    }
                }
                .padding(.top, small ? 10 : 14).padding(.bottom, small ? 16 : 50)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .buttonStyle(FilledButtonStyle())
        .background { backdrop.ignoresSafeArea() }
        .background { picker.frame(width: 1, height: 1).opacity(0.02).accessibilityHidden(true) }
        .preferredColorScheme(.dark) // white status bar
        .onAppear {
            if store.isDemo { keypad = Demo.scenario()?.name == "call-keypad" }
            routeChanged()
        }
        .onChange(of: failed) { if failed { AccessibilityNotification.Announcement(String(localized: "Call failed")).post() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { _ in routeChanged() }
    }

    @ViewBuilder private var backdrop: some View {
        let contact = store.contact(for: call.addr)
        if let image = store.photos.image(contact, large: true) {
            // An overlay: a filling image must not widen the page.
            Color.black.overlay { Image(uiImage: image).resizable().scaledToFill().blur(radius: 34, opaque: true) }
                .overlay(Color.black.opacity(0.5))
                .clipped()
        } else {
            let tint = store.tintColor(for: call.addr, title: contact?.name ?? call.addr)
            LinearGradient(colors: [tint, Color(hex: 0x1A1F2B)], startPoint: .top, endPoint: .bottom)
                .overlay(Color.black.opacity(0.2))
        }
    }

    private func controls(_ side: CGFloat) -> some View {
        HStack(spacing: 34) {
            key("audio", "speaker.wave.2.fill", side, on: speaker) { changeRoute() }
            key("keypad", "circle.grid.3x3.fill", side) { keypad = true }
            key("mute", "mic.slash.fill", side, on: call.muted) { central?.calls.setMuted(!call.muted) }
        }
    }

    private func key(_ title: LocalizedStringKey, _ icon: String, _ side: CGFloat, on: Bool = false, fill: Color = .white.opacity(0.2), _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: side * 0.36)).accessibilityHidden(true)
                    .foregroundStyle(on ? Color(hex: 0x1C232D) : .white)
                    .frame(width: side, height: side)
                    .background(on ? .white : fill, in: Circle())
                Text(title).font(.app(13))
            }
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private static let digits: [(String, String)] = [("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
                                                     ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", "")]

    private func tones(_ side: CGFloat, _ small: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 26), count: 3), spacing: small ? 8 : 16) {
            ForEach(Self.digits, id: \.0) { d, letters in
                Button { central?.calls.sendTone(d) } label: {
                    VStack(spacing: 0) {
                        Text(Fmt.digits(d)).font(.app(34)).frame(height: 38)
                        Text(letters).font(.system(size: 10, weight: .semibold)).tracking(2).frame(height: 12)
                    }
                    .frame(width: side, height: side)
                    .background(.white.opacity(0.2), in: Circle())
                }
                .accessibilityLabel(d)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    // MARK: where the sound goes

    /// The earpiece and the speaker take turns; with AirPods or a car there, iOS's own list opens.
    private func changeRoute() {
        let s = AVAudioSession.sharedInstance()
        if s.availableInputs?.contains(where: { $0.portType != .builtInMic }) == true, picker.open() {
            return
        } else {
            try? s.overrideOutputAudioPort(speaker ? .none : .speaker)
        }
    }

    private func routeChanged() {
        speaker = store.inCall && AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }
}

/// iOS's list of places for the sound. Its own button is never seen; `open` presses it.
private struct RoutePicker: UIViewRepresentable {
    private let view = AVRoutePickerView()

    func makeUIView(context: Context) -> AVRoutePickerView { view }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}

    /// False if this iOS builds its button another way.
    func open() -> Bool {
        guard let button = view.subviews.lazy.compactMap({ $0 as? UIButton }).first else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }
}
