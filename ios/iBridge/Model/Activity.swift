import Foundation

/// One row of the Phone tab's day feed (contract stage 2, feature 13), built on the iPhone from what it stores.
struct Activity: Identifiable, Equatable {
    enum Kind { case text, code, callIn, callOut, missed, away }
    var id: String
    var kind: Kind
    var title: String
    var line: String
    var ts: Date
    var addr: String
    var thread: String?
}

extension Store {
    /// Incoming texts (a text with a one-time code shows as the code), calls and away stretches, newest first.
    /// Outgoing texts are left out: the feed is what happened on the Android phone, not what was written here.
    func activity(limit: Int? = nil) -> [Activity] {
        var texts = messages.values.filter(\.incoming)
        var callItems = Array(calls.values)
        var away = awayLog
        if let limit { // only the newest few of each can make the cut
            texts = Array(texts.sorted { $0.ts > $1.ts }.prefix(limit))
            callItems = Array(callItems.sorted { $0.ts > $1.ts }.prefix(limit))
            away = Array(away.suffix(limit))
        }
        // One lookup per sender: a short code's contact lookup scans every contact.
        var names: [String: String] = [:]
        func title(_ name: String?, _ addr: String) -> String {
            if let name { return Fmt.digits(name) }
            if let t = names[addr] { return t }
            let t = contactName(for: addr).map(Fmt.digits)
                ?? (addr.isEmpty ? String(localized: "Unknown") : Store.dialable(addr) ? Fmt.ltr(Fmt.phone(addr)) : Fmt.digits(addr))
            names[addr] = t
            return t
        }
        var out: [Activity] = texts.map { s in
            let title = title(s.name, s.addr)
            if let code = s.code {
                return Activity(id: "sms-\(s.id)", kind: .code, title: title, line: String(localized: "Code \(Fmt.code(code))"),
                                ts: s.ts, addr: s.addr, thread: s.thread)
            }
            return Activity(id: "sms-\(s.id)", kind: .text, title: title, line: s.body.replacingOccurrences(of: "\n", with: " "),
                            ts: s.ts, addr: s.addr, thread: s.thread)
        }
        out += callItems.map { c in
            let title = title(c.name, c.addr)
            let kind: Activity.Kind, line: String
            switch c.kind {
            case "out":
                kind = .callOut
                line = c.dur > 0 ? String(localized: "Outgoing call, \(Fmt.duration(c.dur))") : String(localized: "Outgoing call")
            case "in":
                kind = .callIn
                line = c.dur > 0 ? String(localized: "Incoming call, \(Fmt.duration(c.dur))") : String(localized: "Incoming call")
            case "rejected":
                kind = .missed; line = String(localized: "Declined call")
            default:
                kind = .missed; line = String(localized: "Missed call")
            }
            return Activity(id: "call-\(c.id)", kind: kind, title: title, line: line, ts: c.ts, addr: c.addr)
        }
        out += away.map { p in
            Activity(id: "away-\(Int(p.from.timeIntervalSince1970))", kind: .away, title: peerName,
                     line: String(localized: "Out of reach for \(Fmt.duration(Int(p.to.timeIntervalSince(p.from))))"), ts: p.from, addr: "")
        }
        out.sort { $0.ts > $1.ts }
        if let limit { return Array(out.prefix(limit)) }
        return out
    }
}

extension Fmt {
    /// "4 min", "1 hr", "42 sec" in the locale's words and digits: one unit, as the feed's rows have room for.
    static func duration(_ seconds: Int) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds < 60 ? [.seconds] : seconds < 3600 ? [.minutes] : [.hours, .minutes]
        return Duration.seconds(max(seconds, 1)).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 1))
    }
}

/// Birthdays and other dates of a contact (contract stage 2, features 8 and 9).
enum ContactDates {
    /// The label above the date: "birthday", "anniversary", or the date's own name.
    static func label(_ d: Contact.Day) -> String {
        switch d.kind {
        case "birthday": String(localized: "birthday")
        case "anniversary": String(localized: "anniversary")
        default: d.label.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "other")
        }
    }

    /// "14 March 1990", or "14 March" without a year; ", in 12 days" when it comes within 30 days. The date is Gregorian
    /// on the wire and shown in the locale's own calendar.
    static func text(_ d: Contact.Day, now: Date = Date()) -> String? {
        let parts = d.d.split(separator: "-").compactMap { Int($0) }
        let year: Int?, month: Int, day: Int
        if d.d.hasPrefix("--"), parts.count == 2 { (year, month, day) = (nil, parts[0], parts[1]) }
        else if parts.count == 3 { (year, month, day) = (parts[0], parts[1], parts[2]) }
        else { return nil }
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let today = cal.startOfDay(for: now)
        guard let next = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(month: month, day: day), matchingPolicy: .nextTime)
        else { return nil }
        let shown: String
        if let year, let date = cal.date(from: DateComponents(year: year, month: month, day: day)) {
            shown = date.formatted(.dateTime.day().month(.wide).year())
        } else {
            shown = next.formatted(.dateTime.day().month(.wide))
        }
        guard let days = cal.dateComponents([.day], from: today, to: next).day, days <= 30 else { return shown }
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .named
        f.unitsStyle = .full
        return String(localized: "\(shown), \(f.localizedString(from: DateComponents(day: days)))")
    }
}
