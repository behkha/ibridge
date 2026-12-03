import SwiftUI
import UIKit

/// Tokens from the approved A Companion mockups (Main, A-Calls, A-Persian).
enum Palette {
    static let ink = Color(hex: 0x0E1A2B)
    static let accent = Color(hex: 0x1D5BD8)
    static let linked = Color(hex: 0x137A4B)
    static let linkedBg = Color(hex: 0xE6F4EC)
    static let linkedFill = Color(hex: 0xB9DFC9)
    static let awayFill = Color(hex: 0xD5D9E0)
    static let linkedInk = Color(hex: 0x0F5E3A)
    static let away = Color(hex: 0xA65300)
    static let awayBg = Color(hex: 0xFFF1E0)
    static let awayInk = Color(hex: 0x7A3E00)
    static let missed = Color(hex: 0xC4001A)
    static let field = Color(hex: 0xEEF0F3)
    static let secondary = Color(hex: 0x6B7380)
    static let preview = Color(hex: 0x5B6472)
    static let caption = Color(hex: 0x3F4A5A)
    static let separator = Color(hex: 0xE3E6EB)
    static let codeBg = Color(hex: 0xF1F5FE)
    static let tabOff = Color(hex: 0x7A8291)
    static let tabBg = Color(hex: 0xF9FAFB)
    static let disabled = Color(hex: 0xB4BAC4)
    /// The call key, as in the Phone app (P2-Calls).
    static let call = Color(hex: 0x34C759)
    static let numberTint = Color(hex: 0x8A93A3)
    static let camera = Color(hex: 0x1B2330)
    static let scanned = Color(hex: 0x3DDC97)
    static let groupedBg = Color(hex: 0xF2F3F6)
    /// The Phone tab's card (F4): its text while linked, its fill while not.
    static let linkedCardInk = Color(hex: 0x0F4D31)
    static let awayCard = Color(hex: 0xE9EBEF)
    static let tints: [Color] = [0x5E6AD2, 0xC2569B, 0x2E8C83, 0xB0702A, 0x6A7B2E].map { Color(hex: $0) }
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
