import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders iBridge's app icons into the asset catalog from ios/iBridge/App/IconArt.swift (the drawings the app's picker
// shows): the primary `AppIcon` (link on blue) and 48 alternates `AppIcon-<glyph>-<colour>` (six glyphs × eight colours).
// Full-size iPhone sets (every point size and scale, plus the 1024 one), opaque PNGs. Then it checks what it wrote.
// Usage: tools/app-icons/run.sh [asset catalog]  (CI runs it before the build; the PNGs are not committed.)

let catalog = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "ios/iBridge/Resources/Assets.xcassets")

struct Slot { var idiom: String; var size: String; var scale: Int; var px: Int }
let slots: [Slot] = [
    Slot(idiom: "iphone", size: "20x20", scale: 2, px: 40), Slot(idiom: "iphone", size: "20x20", scale: 3, px: 60),
    Slot(idiom: "iphone", size: "29x29", scale: 2, px: 58), Slot(idiom: "iphone", size: "29x29", scale: 3, px: 87),
    Slot(idiom: "iphone", size: "40x40", scale: 2, px: 80), Slot(idiom: "iphone", size: "40x40", scale: 3, px: 120),
    Slot(idiom: "iphone", size: "60x60", scale: 2, px: 120), Slot(idiom: "iphone", size: "60x60", scale: 3, px: 180),
    Slot(idiom: "ios-marketing", size: "1024x1024", scale: 1, px: 1024),
]

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

func png(_ icon: AppIcon, px: Int, to url: URL) {
    // No alpha: iOS fills transparent icon pixels with black, and the App Store refuses alpha in the 1024 icon.
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fail("no context") }
    ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: 1, y: -1) // IconArt draws y down
    ctx.interpolationQuality = .high
    icon.draw(in: ctx, side: CGFloat(px))
    guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { fail("no image") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fail("could not write \(url.path)") }
}

func write(_ icon: AppIcon, as name: String) {
    let dir = catalog.appendingPathComponent("\(name).appiconset")
    try? FileManager.default.removeItem(at: dir)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for px in Set(slots.map(\.px)) { png(icon, px: px, to: dir.appendingPathComponent("icon-\(px).png")) }
    let images = slots.map { ["idiom": $0.idiom, "size": $0.size, "scale": "\($0.scale)x", "filename": "icon-\($0.px).png"] }
    let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
    try! json.write(to: dir.appendingPathComponent("Contents.json"))
}

guard FileManager.default.fileExists(atPath: catalog.appendingPathComponent("Contents.json").path) else { fail("not an asset catalog: \(catalog.path)") }
write(.standard, as: "AppIcon")
for icon in AppIcon.all { write(icon, as: icon.setName) }

// Check: every set the catalog holds, every file its Contents.json names, each the right size and opaque.
let sets = try! FileManager.default.contentsOfDirectory(atPath: catalog.path).filter { $0.hasSuffix(".appiconset") }.sorted()
var bytes = 0
for set in sets {
    let dir = catalog.appendingPathComponent(set)
    guard let obj = try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("Contents.json"))) as? [String: Any],
          let images = obj["images"] as? [[String: String]], images.count == slots.count else { fail("\(set): bad Contents.json") }
    for (entry, slot) in zip(images, slots) {
        guard let file = entry["filename"] else { fail("\(set): \(slot.size) has no file") }
        let url = dir.appendingPathComponent(file)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("\(set): \(file) missing or unreadable") }
        guard img.width == slot.px, img.height == slot.px else { fail("\(set): \(file) is \(img.width)×\(img.height), \(slot.size)@\(slot.scale)x needs \(slot.px)") }
        guard [.none, .noneSkipLast, .noneSkipFirst].contains(img.alphaInfo) else { fail("\(set): \(file) has alpha") }
    }
    bytes += (try? FileManager.default.contentsOfDirectory(atPath: dir.path).reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent($1).path)[.size] as? Int) ?? 0) }) ?? 0
}
let alternates = sets.filter { $0 != "AppIcon.appiconset" }
guard sets.contains("AppIcon.appiconset"), alternates.count == AppIcon.all.count,
      Set(alternates) == Set(AppIcon.all.map { "\($0.setName).appiconset" }) else { fail("expected AppIcon and \(AppIcon.all.count) alternates, found \(sets)") }
print("app icons: AppIcon + \(alternates.count) alternates, \(slots.count) slots each, \(bytes / 1024) KB of PNG, all checked")
