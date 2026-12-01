import AVFoundation
import SwiftUI

/// Approved P1 "Viewfinder" (canvas page Screens round 2): the camera fills the screen, typing the code is one tap away.
/// P5-Pairing: after the scan Apple's accessory card opens over the frozen picture, for a phone not set up yet.
struct PairingView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    @Environment(\.dismiss) private var dismiss
    @State private var typing = ["pairing-code", "pairing-done-code"].contains(Demo.scenario()?.name)
    @State private var code = ""
    /// Who we are linking to (the QR carries the Android phone's name), until it is linked or stops with an error.
    @State private var linking: String? = ["pairing-card", "pairing-linking"].contains(Demo.scenario()?.name) ? "Galaxy S21 Ultra" : nil
    @State private var start: PairingStart?
    @State private var startedAt = Date.distantPast
    /// The QR scanned last: ignored while its error shows, so the camera doesn't retry it every frame.
    @State private var lastQR: String?
    @State private var confirmUnlink = false
    /// Linked: the code becomes a tick, then the screen closes.
    @State private var done: Date? = Demo.scenario()?.name.hasPrefix("pairing-done") == true ? .now : nil
    private let hasCamera = AVCaptureDevice.default(for: .video) != nil && AVCaptureDevice.authorizationStatus(for: .video) != .denied

    private var busy: Bool { linking != nil && store.pairingError == nil }

    var body: some View {
        Group {
            if typing { codeEntry } else { viewfinder }
        }
        .preferredColorScheme(typing ? Appearance.current.scheme : .dark) // light status bar over the camera
        .onChange(of: store.link) { if store.link == .linked, store.pairingError == nil { finish() } }
        .unlinkDialog($confirmUnlink, store: store, pairing: true) {
            central?.unpair()
            store.pairingError = nil
            linking = nil
            lastQR = nil // the camera sees the other phone's code again and goes on
        }
    }

    private func begin(_ start: PairingStart) {
        if start != self.start { startedAt = Date() }
        self.start = start
        linking = start.name ?? ""
        central?.pair(start)
    }

    private func finish() {
        guard done == nil else { return }
        guard Motion.active else { dismiss(); return }
        withAnimation(.linear(duration: 0.17)) { done = .now }
        AccessibilityNotification.Announcement(String(localized: "Linked to \(Fmt.isolate(store.peerName))")).post()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) {
            if store.peer != nil, store.pairingError == nil { dismiss() } else { done = nil } // unlinked meanwhile
        }
    }

    /// The tick's place, under the heading: the boxes' or the reticle's own, and the words below it.
    private func tick(_ size: CGSize, radius: CGFloat, ink: Color) -> some View {
        Clip(start: done, length: DotTick.length) { t in
            DotTick(t: t, size: size, radius: radius)
                .overlay(alignment: .bottom) {
                    Text("Linked to \(Fmt.isolate(store.peerName))").font(.app(22, .semibold)).foregroundStyle(ink)
                        .multilineTextAlignment(.center).lineLimit(2).frame(width: 320).fixedSize(horizontal: false, vertical: true)
                        .opacity(t < 0.283 ? 0 : 1 - Table.at(t - 0.283, Table.words, 0.667) / 214)
                        .offset(y: 46 - size.height / 2 + 48)
                }
        }
        .accessibilityElement(children: .combine)
    }

    private func cancel() { central?.cancelPairing(); store.pairingError = nil; dismiss() }

    private func switchMode() { central?.cancelPairing(); typing.toggle(); store.pairingError = nil; linking = nil; lastQR = nil; code = "" }

    // MARK: camera

    private var viewfinder: some View {
        ZStack {
            Palette.camera.ignoresSafeArea()
            QRScanner(frozen: store.cardOpen) { text in
                guard !busy, done == nil, !confirmUnlink, store.pairingError == nil || text != lastQR, let start = PairingStart.parse(text) else { return }
                lastQR = text
                begin(start)
            }
            .ignoresSafeArea()
            if hasCamera {
                Color.black.opacity(store.cardOpen ? 0.68 : 0.45).ignoresSafeArea().allowsHitTesting(false)
                // Extra shade at the top so Cancel and the title stay readable over a bright feed.
                LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .center)
                    .ignoresSafeArea().allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                HStack {
                    Button("Cancel", action: cancel)
                        .font(.app(17)).foregroundStyle(.white).frame(height: 44)
                        .opacity(done == nil ? 1 : 0)
                    Spacer()
                }
                Text("Scan the code on your Android phone")
                    .font(.app(28, .bold)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(.top, 24).padding(.horizontal, 8)
                    .opacity(done == nil ? 1 : 0)
                Spacer(minLength: 24)
                Group {
                    if done != nil {
                        tick(CGSize(width: 250, height: 250), radius: 2, ink: .white)
                    } else {
                        Reticle(color: busy ? Palette.scanned : .white).frame(width: 250, height: 250)
                    }
                }
                    .transition(.identity)
                    .overlay {
                        if !hasCamera, done == nil { Text("Camera not available").font(.app(15)).foregroundStyle(.white.opacity(0.8)) }
                    }
                Spacer(minLength: 24)
                VStack(spacing: 12) {
                    if let card = statusCard { card.environment(\.colorScheme, .light) } // the same over every picture
                    if !busy { footer }
                }
                .opacity(store.cardOpen || done != nil ? 0 : 1)
                .frame(minHeight: 140, alignment: .bottom) // a status card and a button: the reticle stays put without them
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 24)
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var footer: some View {
        switch store.pairingFix {
        case .connect: capsule("Connect", filled: true, retry)
        case .tryAgain: capsule("Try again", filled: true, retry)
        case .unlink: capsule("Unlink \(Fmt.isolate(store.peerName))", filled: true) { confirmUnlink = true }
        case nil: capsule("Type code instead", filled: false, switchMode)
        }
    }

    private func capsule(_ title: LocalizedStringKey, filled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.app(17, .semibold)).foregroundStyle(filled ? Color(hex: 0x0E1A2B) : .white)
                .padding(.horizontal, 24).frame(height: 50)
                .background(filled ? .white : .white.opacity(0.18), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The same code again; one scanned 4 minutes ago may be renewed on Android by now, so the camera reads it again instead.
    private func retry() {
        if let start, Date().timeIntervalSince(startedAt) < 240 { begin(start); return }
        store.pairingError = nil
        linking = nil
        lastQR = nil
    }

    // MARK: typed code

    private var codeEntry: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
                Button("Scan instead", action: switchMode)
            }
            .font(.app(17)).foregroundStyle(Palette.accent).frame(height: 44)
            .opacity(done == nil ? 1 : 0)
            VStack(spacing: 28) {
                Text("Type the code under the QR")
                    .font(.app(28, .bold)).foregroundStyle(Palette.ink).multilineTextAlignment(.center)
                    .opacity(done == nil ? 1 : 0)
                Group {
                    if done != nil {
                        tick(CGSize(width: 318, height: 57), radius: 12, ink: Palette.ink)
                    } else {
                        CodeBoxes(code: $code)
                    }
                }
                .transition(.identity)
                Button {
                    guard let c = PairingStart.normalizeCode(code) else { return }
                    begin(.code(c))
                } label: {
                    Text("Pair").font(.app(17, .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 52).background(Palette.fill, in: Capsule())
                }
                .buttonStyle(FilledButtonStyle())
                .disabled(PairingStart.normalizeCode(code) == nil || busy)
                .opacity(done == nil ? 1 : 0)
                if done == nil, let card = statusCard { card }
            }
            .padding(.horizontal, 8).padding(.top, 24)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 6)
        .background(Palette.page)
    }

    // MARK: linking / error

    private var statusCard: StatusCard? {
        if let err = store.pairingError {
            // The error strings are "What happened. What to do." The first sentence is the title; a phone's name inside an
            // isolate may hold dots of its own ("Dr. Ali's S21").
            let parts = Self.sentences(err)
            return StatusCard(kind: .problem, title: parts.0, detail: parts.1) {
                store.pairingError = nil; linking = nil; lastQR = nil // tap to try the same QR again
            }
        }
        guard let name = linking else { return nil }
        let title = name.isEmpty ? String(localized: "Linking to your Android phone") : String(localized: "Linking to \(name)")
        return StatusCard(kind: .working, title: title, detail: String(localized: "Keep both phones close."))
    }
}

extension PairingView {
    /// Splits at the first ". " outside a first-strong isolate.
    static func sentences(_ s: String) -> (String, String?) {
        var depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\u{2068}" { depth += 1 } else if c == "\u{2069}" { depth = max(0, depth - 1) }
            let next = s.index(after: i)
            if depth == 0, c == ".", next == s.endIndex || s[next] == " " {
                let detail = s[next...].trimmingCharacters(in: .whitespaces)
                return (String(s[..<i]), detail.isEmpty ? nil : detail)
            }
            i = next
        }
        return (s, nil)
    }
}

/// Six boxes, 3 + 3, over one hidden text field. The code reads left to right in every language.
private struct CodeBoxes: View {
    @Binding var code: String
    @FocusState private var focused: Bool

    var body: some View {
        let chars = Array(code)
        HStack(spacing: 6) {
            ForEach(0..<6, id: \.self) { i in
                Text(i < chars.count ? String(chars[i]) : "")
                    .font(.app(28, .bold)).foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 56)
                    .background(Palette.field, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(i == min(chars.count, 5) && focused ? Palette.accent : .clear, lineWidth: 2))
                if i == 2 { Spacer().frame(width: 12) }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .background {
            TextField("", text: $code)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable)
                .focused($focused).opacity(0.02).allowsHitTesting(false)
                .onChange(of: code) {
                    let clean = String(code.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(6))
                    if clean != code { code = clean }
                }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { focused = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pairing code, 6 characters")
        .accessibilityValue(code)
    }
}

/// Linking (green, spinner) or a problem (orange), on the camera or under the code boxes.
struct StatusCard: View {
    enum Kind { case working, problem }
    var kind: Kind
    var title: String
    var detail: String?
    var onTap: (() -> Void)? = nil

    var body: some View {
        if let onTap {
            Button(action: onTap) { card }.buttonStyle(.plain)
        } else {
            card
        }
    }

    @ViewBuilder private var card: some View {
        let ink = kind == .working ? Palette.linkedInk : Palette.awayInk
        HStack(spacing: 12) {
            if kind == .working {
                ProgressView().tint(ink)
            } else {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.away)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.app(17, .semibold))
                if let detail { Text(detail).font(.app(15)) }
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(kind == .working ? Palette.linkedBg : Palette.awayBg, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// Four corner brackets.
private struct Reticle: View {
    var color: Color

    var body: some View {
        Canvas { ctx, size in
            let l: CGFloat = 34, w = size.width, h = size.height, i: CGFloat = 2
            var p = Path()
            p.move(to: .init(x: i, y: l)); p.addLine(to: .init(x: i, y: i)); p.addLine(to: .init(x: l, y: i))
            p.move(to: .init(x: w - l, y: i)); p.addLine(to: .init(x: w - i, y: i)); p.addLine(to: .init(x: w - i, y: l))
            p.move(to: .init(x: w - i, y: h - l)); p.addLine(to: .init(x: w - i, y: h - i)); p.addLine(to: .init(x: w - l, y: h - i))
            p.move(to: .init(x: l, y: h - i)); p.addLine(to: .init(x: i, y: h - i)); p.addLine(to: .init(x: i, y: h - l))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// AVFoundation QR reader. Shows a plain panel where there is no camera (the Simulator).
struct QRScanner: UIViewRepresentable {
    /// Keeps the last picture.
    var frozen = false
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.backgroundColor = .clear
        // No camera (the Simulator) or no permission: the dark surface behind stays, "Type code instead" still works.
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { return v }
        let session = AVCaptureSession()
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        session.addOutput(output)
        output.setMetadataObjectsDelegate(context.coordinator, queue: .main)
        output.metadataObjectTypes = [.qr]
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.session = session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        context.coordinator.onCode = onCode
        uiView.previewLayer.connection?.isEnabled = !frozen
    }

    static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) { coordinator.session?.stopRunning() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: (String) -> Void
        var session: AVCaptureSession?
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            if let s = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue { onCode(s) }
        }
    }
}
