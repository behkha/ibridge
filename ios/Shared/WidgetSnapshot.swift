import Foundation

/// What a Phone tab feed row is about.
enum ActivityKind: String, Codable { case text, code, callIn, callOut, missed, away }

/// What the widget shows, written by the app to the shared container as `widget.json` (contract stage 4). Strings are
/// ready to show, in the app's language; no message text while the Face ID lock is on.
struct WidgetSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable {
        var kind: ActivityKind
        var title: String
        var line: String
        var ts: Date
    }

    var name: String
    var linked: Bool
    /// Out of reach since; nil while linked, or when not known.
    var since: Date?
    /// 0 to 100; nil before the first `status`.
    var battery: Int?
    var charging: Bool
    /// The three newest feed items, newest first.
    var items: [Item]
    var written: Date

    /// The widget says how old it is past this.
    static let staleAfter: TimeInterval = 15 * 60

    func stale(at now: Date) -> Bool { now.timeIntervalSince(written) > Self.staleAfter }

    /// Nil when there is no shared container (the build without the widget).
    static var file: URL? { AppGroup.container?.appendingPathComponent("widget.json") }

    static func read() -> WidgetSnapshot? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}
