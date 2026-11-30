import Foundation
import ImageIO
import Observation
import UIKit

/// Contacts' photos (PROTOCOL.md 6, "Favorites and photos"): asked for one part at a time, kept as files, never in `store.json`.
@Observable
@MainActor
final class Photos {
    /// Files on disk, as "<contact id>-<photo key>-<size>".
    private var have: Set<String> = []
    @ObservationIgnored private let cache = NSCache<NSString, UIImage>()

    /// Sends one message on the live link; false while not live. Set by the central.
    @ObservationIgnored var send: (([String: Any]) -> Bool)?
    /// Demo only: drawn portraits, by contact id.
    @ObservationIgnored var demo: [String: UIImage] = [:]

    private struct Want: Equatable {
        var id: String, key: String, size: String
        var stem: String { "\(id)-\(key)-\(size)" }
    }
    private struct Loading {
        var want: Want
        var data = Data()
        var part = 0
    }
    @ObservationIgnored private var todo: [Want] = []
    /// The contact page last opened: first, whatever `todo` holds.
    @ObservationIgnored private var opened: Want?
    @ObservationIgnored private var loading: Loading?
    /// Not to be asked for again on this link: none there, or no answer.
    @ObservationIgnored private var skip: Set<String> = []
    /// Stale timeouts check it and do nothing.
    @ObservationIgnored private var epoch = 0

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("photos", isDirectory: true)
    }

    private static func file(_ stem: String) -> URL { dir.appendingPathComponent(stem + ".jpg") }

    /// Id and key come from the other phone and become a file name: digits (and dots in a key) only.
    private static func want(_ c: Contact, _ size: String) -> Want? {
        guard let key = c.photo, key.count < 40, key.first == "f" || key.first == "t",
              key.dropFirst().allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              !c.id.isEmpty, c.id.count < 20, c.id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Want(id: c.id, key: key, size: size)
    }

    func load() {
        var dir = Self.dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
        have = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".jpg") }.map { String($0.dropLast(4)) })
    }

    /// The contact's photo at hand: the size asked for, else the other one.
    func image(_ c: Contact?, large: Bool = false) -> UIImage? {
        guard let c else { return nil }
        if let d = demo[c.id] { return d }
        for size in large ? ["l", "s"] : ["s", "l"] {
            guard let stem = Self.want(c, size)?.stem, have.contains(stem) else { continue }
            if let i = cache.object(forKey: stem as NSString) { return i }
            if let i = UIImage(contentsOfFile: Self.file(stem).path) {
                cache.setObject(i, forKey: stem as NSString)
                return i
            }
        }
        return nil
    }

    // MARK: loading

    /// What to ask for, most wanted first: favorites large, then everyone small, in the order given.
    func plan(favorites: [Contact], everyone: [Contact]) {
        todo = favorites.compactMap { Self.want($0, "l") } + everyone.compactMap { Self.want($0, "s") }
    }

    /// The open contact page goes first.
    func open(_ c: Contact) { opened = Self.want(c, "l") }

    /// A photo waits between two parts for the link to be idle.
    @ObservationIgnored private var paused = false

    /// Asks for the next photo. `idle`: the link is live, with no sync and no call on it.
    func pump(idle: Bool) {
        guard idle else { return }
        if paused {
            paused = false
            if !ask() { loading = nil }
        }
        guard loading == nil else { return }
        while let w = opened ?? todo.first {
            if opened != nil { opened = nil } else { todo.removeFirst() }
            if have.contains(w.stem) || skip.contains(w.stem) { continue }
            loading = Loading(want: w)
            if !ask() { todo.insert(w, at: 0); loading = nil }
            return
        }
    }

    private func ask() -> Bool {
        guard let l = loading else { return false }
        guard send?(["t": "photo", "id": l.want.id, "key": l.want.key, "size": l.want.size, "part": l.part]) == true else { return false }
        epoch += 1
        let mine = epoch
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.timedOut(mine) }
        return true
    }

    /// Set by the central: nothing better to do on the link (asked before every part).
    @ObservationIgnored var isIdle: () -> Bool = { false }
    /// Set by the central: a call rings or is relayed, so Android answers once it is over.
    @ObservationIgnored var waitsForCall: () -> Bool = { false }
    @ObservationIgnored var onFree: () -> Void = {}

    private func timedOut(_ e: Int) {
        guard e == epoch, let l = loading else { return }
        if waitsForCall() { waited = true }
        if waited {
            waited = waitsForCall() // one more full wait after the call
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.timedOut(e) }
            return
        }
        skip.insert(l.want.stem)
        loading = nil
        onFree()
    }

    @ObservationIgnored private var waited = false

    func received(_ m: [String: Any]) {
        guard var l = loading, m.str("id") == l.want.id, m.str("key") == l.want.key, m.str("size") == l.want.size else { return }
        if m.bool("none") == true { return finish(l.want, nil) }
        guard let part = m.int("part"), part == l.part else { return } // an answer to an earlier ask
        guard let parts = m.int("parts"), (1...60).contains(parts),
              let data = m.str("data").flatMap({ Data(base64Encoded: $0) }) else { return finish(l.want, nil) }
        l.data += data
        l.part += 1
        loading = l
        if l.part >= parts { finish(l.want, l.data) } else if isIdle() { if !ask() { loading = nil } } else { epoch += 1; paused = true }
    }

    private func finish(_ w: Want, _ data: Data?) {
        loading = nil
        epoch += 1
        guard let data, Self.fits(data),
              (try? data.write(to: Self.file(w.stem), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else {
            skip.insert(w.stem)
            return
        }
        have.insert(w.stem)
    }

    /// An image of at most 720 px (checked before decoding: a small file can claim a huge one).
    private static func fits(_ data: Data) -> Bool {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...720).contains(w) && (1...720).contains(h)
    }

    /// The link dropped: the half-read photo starts over on the next one.
    func linkLost() {
        if let l = loading { todo.insert(l.want, at: 0) }
        loading = nil
        paused = false
        skip = []
        epoch += 1
    }

    /// Drops photos that contacts no longer name.
    func prune(_ contacts: [Contact]) {
        let keep = Set(contacts.flatMap { c in ["s", "l"].compactMap { Self.want(c, $0)?.stem } })
        for stem in have.subtracting(keep) {
            try? FileManager.default.removeItem(at: Self.file(stem))
            cache.removeObject(forKey: stem as NSString)
            have.remove(stem)
        }
        todo.removeAll { !keep.contains($0.stem) }
    }
}
