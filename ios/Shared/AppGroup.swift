import Foundation

/// The App Group the app and its widget share (contract stage 4). Both entitlements declare `group.app.ibridge.ios`; with a
/// free Apple ID, AltServer registers it as `group.app.ibridge.ios.<team id>` and writes the groups it signed into each
/// bundle's Info.plist under `ALTAppGroups` (AltStore `ALTDeviceManager+Installation.swift`). Tried in order: this bundle's
/// list, the app's (from the widget), the declared id; the first iOS opens a container for wins. Nil in the build without
/// the widget, which carries no group.
enum AppGroup {
    static let declared = "group.app.ibridge.ios"

    static let id: String? = {
        let here = Bundle.main.bundleURL
        // The widget lives in …/iBridge.app/PlugIns/iBridgeWidget.appex.
        let app = here.pathExtension == "appex" ? here.deletingLastPathComponent().deletingLastPathComponent() : here
        let own = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        let parent = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))?["ALTAppGroups"] as? [String] ?? []
        let candidates = (own + parent).filter { $0.hasPrefix(declared) } + [declared]
        return candidates.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    static var container: URL? { id.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) } }
}
