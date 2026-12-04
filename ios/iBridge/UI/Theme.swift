import SwiftUI
import UIKit

/// Tokens from the approved A Companion mockups (Main, A-Calls, A-Persian), each with its dark value
/// (M8-MotionTheme, "Black"). Text reaches 4.5:1 on every surface it is drawn on.
enum Palette {
    static let page = dynamic(0xFFFFFF, 0x000000)
    /// A group in Settings.
    static let card = dynamic(0xFFFFFF, 0x15191F)
    static let groupedBg = dynamic(0xF2F3F6, 0x000000)
    static let field = dynamic(0xEEF0F3, 0x1B2027)
    static let codeBg = dynamic(0xF1F5FE, 0x101B33)
    static let ink = dynamic(0x0E1A2B, 0xEEF1F5)
    static let secondary = dynamic(0x646C79, 0x98A2B1)
    static let preview = dynamic(0x5B6472, 0xA9B2BF)
    static let caption = dynamic(0x3F4A5A, 0xC2C9D3)
    static let separator = dynamic(0xE3E6EB, 0x262C35)
    static let pinnedSeparator = dynamic(0xDDE6FA, 0x22345A)
    /// Blue text and icons; under white labels it is `fill`.
    static let accent = dynamic(0x1D5BD8, 0x7AA5FF)
    static let fill = Color(hex: 0x1D5BD8)
    static let pinOff = dynamic(0xC9D6F3, 0x2F4470)
    static let linked = dynamic(0x137A4B, 0x34C98A)
    static let linkedBg = dynamic(0xE6F4EC, 0x0D2A1C)
    static let linkedFill = dynamic(0xB9DFC9, 0x19503A)
    static let linkedInk = dynamic(0x0F5E3A, 0x8CE0B4)
    static let phoneInk = dynamic(0x0F4D31, 0xA5E8C6)
    static let linkedTrack = dynamic(0xC5E4D2, 0x1A4432)
    /// Green under white text and the white tick.
    static let strip = Color(hex: 0x137A4B)
    static let awayFill = dynamic(0xD5D9E0, 0x333B47)
    static let away = dynamic(0xA65300, 0xF5A54A)
    static let awayBg = dynamic(0xFFF1E0, 0x33210A)
    static let awayInk = dynamic(0x7A3E00, 0xF8D2A2)
    static let missed = dynamic(0xC4001A, 0xFF6676)
    static let pillOff = dynamic(0x4A5260, 0xB4BCC8)
    static let tabOff = dynamic(0x666E7C, 0x98A2B1)
    static let tabBg = dynamic(0xF9FAFB, 0x0B0E12)
    static let disabled = dynamic(0xB4BAC4, 0x4E5868)
    static let chevron = dynamic(0xC4C8CF, 0x5A6372)
    static let stat = dynamic(0xFFFFFF, 0xFFFFFF, alpha: 0.7, dark: 0.08)
    /// The chosen part of a segmented control.
    static let thumb = dynamic(0xFFFFFF, 0x3A414C)
    /// The call key, as in the Phone app (P2-Calls).
    static let call = Color(hex: 0x34C759)
    static let end = Color(hex: 0xFF3B30)
    static let numberTint = Color(hex: 0x6B7484)
    static let camera = Color(hex: 0x1B2330)
    static let scanned = Color(hex: 0x3DDC97)
    /// The feed's circles for a text and a missed call (F4).
    static let textBg = dynamic(0xE8EFFD, 0x13234A)
    static let missedBg = dynamic(0xFDE8EB, 0x3A1218)
    /// The Phone tab's card while out of reach (F4).
    static let awayCard = dynamic(0xE9EBEF, 0x1B2027)
    static let tints: [Color] = [0x5E6AD2, 0xB84C92, 0x28807A, 0xA46724, 0x6A7B2E].map { Color(hex: $0) }

    private static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, dark darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: darkAlpha) : UIColor(hex: light, alpha: alpha) })
    }
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension Font {
    static var isPersian: Bool { Locale.current.language.languageCode?.identifier == "fa" }

    /// SF Pro, or Vazirmatn for Persian when the font files are bundled (static weights, see project.yml).
    static func app(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if isPersian {
            let face: String
            switch weight {
            case .bold, .heavy, .black: face = "Vazirmatn-Bold"
            case .semibold: face = "Vazirmatn-SemiBold"
            case .medium: face = "Vazirmatn-Medium"
            default: face = "Vazirmatn-Regular"
            }
            if UIFont(name: face, size: size) != nil { return .custom(face, size: size) }
        }
        return .system(size: size, weight: weight)
    }
}

extension Text {
    /// Not in Persian: Vazirmatn's tabular digits stand apart.
    func tabularDigits() -> Text { Font.isPersian ? self : monospacedDigit() }
}

enum Fmt {
    /// "14:08" today, "Yesterday", a weekday this week, else a short date. 24-hour as in the mockups.
    static func when(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return time(d) }
        if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(date: .numeric, time: .omitted)
    }

    /// Fixed 24-hour "HH:mm" as in the mockups; the locale still supplies the digits (۱۴:۰۸ in Persian).
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = .current
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ d: Date) -> String { clock.string(from: d) }

    /// Day separator in a conversation: "Today", "Yesterday", a weekday this week, else a date.
    static func day(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return String(localized: "Today") }
        if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    /// "0912 111 0001" for an Iranian mobile typed locally, else the number as stored. Locale digits.
    static func phone(_ n: String, localDigits: Bool = true) -> String {
        let digits: (String) -> String = localDigits ? Fmt.digits : { $0 }
        let d = n.filter(\.isNumber)
        if n.allSatisfy({ $0.isNumber }), d.hasPrefix("09"), d.count > 4 {
            var parts = [String(d.prefix(4))]
            let rest = d.dropFirst(4)
            if !rest.isEmpty { parts.append(String(rest.prefix(3))) }
            if rest.count > 3 { parts.append(String(rest.dropFirst(3))) }
            return digits(parts.joined(separator: " "))
        }
        if n.hasPrefix("+98"), n.dropFirst().allSatisfy(\.isNumber), d.count > 5 {
            // +98 912 111 0001; shorter service numbers in threes: +98 500 031 04
            let rest = Array(d.dropFirst(2))
            var groups: [String] = []
            var i = 0
            while i < rest.count {
                let size = rest.count - i <= 4 ? rest.count - i : 3
                groups.append(String(rest[i..<i + size])); i += size
            }
            return digits("+98 " + groups.joined(separator: " "))
        }
        return digits(n)
    }

    /// Locale digits (Persian digits in Persian).
    static func digits(_ s: String) -> String {
        guard Font.isPersian else { return s }
        return String(s.map { ch in ch.isASCII && ch.isNumber ? Character(UnicodeScalar(0x06F0 + Int(String(ch))!)!) : ch })
    }

    /// "66%", in the locale's digits. Rounded down: never 100 before the end.
    static func percent(_ v: Double) -> String { ((v * 100).rounded(.down) / 100).formatted(.percent.precision(.fractionLength(0))) }

    /// A battery level from Android, 0 to 100: "29%" (`percent` rounds down, and 0.29 × 100 is just under 29).
    static func battery(_ level: Int) -> String { (Double(level) / 100).formatted(.percent.precision(.fractionLength(0))) }

    /// "482 913": groups of three.
    static func code(_ c: String) -> String {
        guard c.count == 6 else { return digits(c) }
        return digits(String(c.prefix(3)) + " " + String(c.suffix(3)))
    }

    /// A name inside other-direction text (a Latin phone name in Persian): first-strong isolate.
    static func isolate(_ s: String) -> String { "\u{2068}\(s)\u{2069}" }

    /// A phone number inside right-to-left text: left-to-right isolate, so "+۹۸ ۹۱۲ …" keeps its order.
    static func ltr(_ s: String) -> String { "\u{2066}\(s)\u{2069}" }

    static func initials(_ title: String) -> String {
        let words = title.split(separator: " ").filter { !$0.isEmpty }
        guard let first = words.first else { return "" }
        if first.allSatisfy({ $0.isNumber || $0 == "+" }) {
            // A full international number would show its country code ("98") on every unknown sender: person glyph instead.
            return first.hasPrefix("+") ? "" : String(title.filter(\.isNumber).prefix(2))
        }
        let letters = words.compactMap { $0.first(where: \.isLetter) } // skip emoji and symbols
        if let f = letters.first, isRTL(String(f)) { return String(f) }
        return letters.prefix(2).map { String($0).uppercased() }.joined()
    }

    /// True when the text's first strong letter is right-to-left (Persian, Arabic, Hebrew).
    static func isRTL(_ s: String) -> Bool {
        for u in s.unicodeScalars where u.properties.isAlphabetic {
            return (0x0590...0x08FF).contains(Int(u.value)) || (0xFB1D...0xFEFF).contains(Int(u.value))
        }
        return false
    }

    /// The name to show under a small avatar: the first word that isn't a title like "Dr.".
    static func firstName(_ title: String) -> String {
        let words = title.split(separator: " ").map(String.init)
        if words.count > 2 { return title } // "Dr. Moradi Clinic": one word of it says too little
        return words.first { !$0.hasSuffix(".") } ?? title
    }
}
