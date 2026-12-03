import Foundation
import WidgetKit

/// Keeps the widget's snapshot (contract stage 4) in step with the store. The store asks after anything that may change it
/// (and at every pong, so a quiet live link is rewritten before it looks old);
/// a check runs at most once every 2 s, writes only when the snapshot differs, and reloads the widget at once for the link
/// or the feed, at most once a minute for the battery alone (WidgetKit budgets reloads). Without a shared container (the
/// build without the widget) it does nothing.
@MainActor
final class WidgetFeed {
    private var due = false
    /// What the file holds; read from it once.
    private var current: WidgetSnapshot?
    private var read = false
    private var lastReload = Date.distantPast
    private var reloadHeld = false

    /// Since when the link has been settling (connecting at launch, no away stretch open yet).
    private var settling: Date?

    func soon(_ store: Store) {
        guard !due, WidgetSnapshot.file != nil else { return }
        due = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak store] in
            MainActor.assumeIsolated {
                self.due = false
                guard let store else { return }
                guard var next = store.widgetSnapshot(private: AppLock.isOn) else { self.settling = nil; self.publish(nil); return }
                // Launching or relinking: for half a minute the link shown stays as it was (rows, lock and name still
                // update); after that, not linked is the truth.
                if store.link == .connecting && store.awaySince == nil {
                    let first = self.settling == nil
                    let since = self.settling ?? Date()
                    self.settling = since
                    if Date().timeIntervalSince(since) < 30 {
                        if !self.read { self.current = WidgetSnapshot.read(); self.read = true }
                        next.linked = self.current?.linked ?? false
                        next.since = self.current?.since
                        if first { // one look once the half minute is over
                            DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak store] in
                                MainActor.assumeIsolated { store?.widgetSoon() }
                            }
                        }
                    }
                } else {
                    self.settling = nil
                }
                self.publish(next)
            }
        }
    }

    /// `next` nil: not paired, the widget shows "Open iBridge".
    private func publish(_ next: WidgetSnapshot?) {
        guard let file = WidgetSnapshot.file else { return }
        if !read { current = WidgetSnapshot.read(); read = true }
        guard let next else {
            guard current != nil else { return }
            try? FileManager.default.removeItem(at: file)
            current = nil
            reload()
            return
        }
        var same = next, batteryAside = next
        same.written = current?.written ?? next.written
        batteryAside.battery = current?.battery; batteryAside.charging = current?.charging ?? next.charging
        batteryAside.written = same.written
        let ageing = current.map { next.written.timeIntervalSince($0.written) > WidgetSnapshot.staleAfter - 60 } ?? false
        if same == current && !(ageing && next.linked) { return } // unchanged; while linked, rewritten before it looks old
        guard let data = try? JSONEncoder().encode(next),
              (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return }
        let minor = batteryAside == current || same == current // the battery alone, or only the age
        current = next
        if minor { reloadSoon() } else { reload() }
    }

    private func reload() {
        lastReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func reloadSoon() {
        let wait = 60 - Date().timeIntervalSince(lastReload)
        if wait <= 0 { reload(); return }
        guard !reloadHeld else { return }
        reloadHeld = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            MainActor.assumeIsolated { self.reloadHeld = false; self.reload() }
        }
    }
}

extension Store {
    /// Asks for a widget check (see `WidgetFeed`).
    func widgetSoon() {
        guard !isDemo else { return }
        widget.soon(self)
    }

    /// Nil when not paired. `private`: the Face ID lock is on, so the rows say only what kind of item it is: a widget shows
    /// on a locked Home Screen.
    func widgetSnapshot(private hide: Bool, now: Date = Date()) -> WidgetSnapshot? {
        guard peer != nil else { return nil }
        let items = activity(limit: 3).map { a in
            WidgetSnapshot.Item(kind: a.kind, title: a.title, line: hide ? Self.kindName(a.kind) ?? a.line : a.line, ts: a.ts)
        }
        let battery = status.map(\.battery).flatMap { $0 >= 0 ? $0 : nil }
        return WidgetSnapshot(name: peerName, linked: link == .linked, since: link == .linked ? nil : awaySince,
                              battery: battery, charging: status?.charging ?? false, items: items, written: now)
    }

    /// A text's or a code's line without what it says; nil for calls and away stretches, whose lines already only say
    /// what happened ("Missed call", "Declined call", "Incoming call, 4 min").
    private static func kindName(_ k: ActivityKind) -> String? {
        switch k {
        case .text: String(localized: "Text")
        case .code: String(localized: "One-time code")
        default: nil
        }
    }
}
