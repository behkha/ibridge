import Foundation

/// "Flag in place" (design/mockups/F4-Features.html section 4; contract stage 3). Foundation only: `tools/spam-check`
/// compiles this file on its own. Nothing is deleted or blocked: a flagged text is greyed, its links are off, its
/// notification is silent.
///
/// Only an incoming text from a sender who is not a contact, without a one-time code, in a chat the user never wrote in,
/// is scored. Points: a link +2; a shortener, lookalike, IP or punycode host +2; prize, payment, urgency and
/// account-blocked wording +1 per kind, at most +2. Flagged at 3: a link alone never flags, whoever sends it (a seller, a
/// courier, a colleague texting a link is common); it takes a risky host or risky wording on top.
enum Spam {
    static let threshold = 3

    /// What the gates need besides the text; the store knows these, the scorer doesn't look them up.
    struct Input {
        var sender: String
        var body: String
        var incoming = true
        var fromContact = false
        var hasCode = false
        var userWrote = false
    }

    struct Score: Equatable {
        var points = 0
        var reasons: [String] = []
        var flagged: Bool { points >= Spam.threshold }
    }

    /// The gates, then the score. The store caches `score(sender:body:)` per text and applies the gates itself.
    static func check(_ t: Input) -> Bool {
        gated(t) ? false : score(sender: t.sender, body: t.body).flagged
    }

    static func gated(_ t: Input) -> Bool { !t.incoming || t.fromContact || t.hasCode || t.userWrote }

    /// The content's score: depends on the sender's number and the text only.
    static func score(sender: String, body: String) -> Score {
        var s = Score()
        let text = normalise(body)
        let found = links(in: text)
        if !found.isEmpty { s.points += 2; s.reasons.append("link") }
        if let risky = found.lazy.compactMap({ riskyHost($0.host) }).first { s.points += 2; s.reasons.append(risky) }
        let kinds = wording(text)
        if !kinds.isEmpty { s.points += min(kinds.count, 2); s.reasons += kinds }
        return s
    }

    // MARK: normalising

    /// Lower case; Arabic ي ك → Persian ی ک; Persian and Arabic digits → ASCII; ZWNJ, tatweel and vowel marks out.
    static func normalise(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.lowercased().unicodeScalars {
            switch u.value {
            case 0x064A, 0x0649: out.append("ی")                       // ي ى
            case 0x0643: out.append("ک")                               // ك
            case 0x0629, 0x06C0: out.append("ه")                       // ة ۀ
            case 0x0623, 0x0625, 0x0622: out.append("ا")               // أ إ آ
            case 0x0624: out.append("و")                               // ؤ
            case 0x06F0...0x06F9: out.append(Unicode.Scalar(u.value - 0x06F0 + 0x30)!)
            case 0x0660...0x0669: out.append(Unicode.Scalar(u.value - 0x0660 + 0x30)!)
            case 0x200C, 0x200D, 0x0640, 0x064B...0x0652, 0x0670: continue // ZWNJ, ZWJ, tatweel, harakat
            case 0x00A0, 0x2009, 0x202F: out.append(" ")
            default: out.append(u)
            }
        }
        return String(out)
    }

    // MARK: links

    struct Link: Equatable {
        var range: Range<String.Index>
        var host: String
        /// Something a tap can open: with a scheme.
        var url: String
    }

    /// Hosts written with a scheme or `www.`, or bare ones ending in a TLD people text (`bit.ly/3xPost`, `sep-bank.co/verify`).
    static func links(in text: String) -> [Link] {
        let ns = text as NSString
        return linkPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let r = Range(m.range, in: text), let hr = Range(m.range(at: 2), in: text) else { return nil }
            let host = text[hr].lowercased()
            let scheme = m.range(at: 1).location != NSNotFound
            let isIP = host.allSatisfy { $0.isNumber || $0 == "." }
            if isIP {
                let parts = host.split(separator: ".")
                // "1.200.000.000" is an amount: an address part has no leading zero.
                guard parts.count == 4, parts.allSatisfy({ (Int($0) ?? 256) < 256 && ($0.count == 1 || !$0.hasPrefix("0")) }) else { return nil }
                // "12.30.10.2" in a sentence is no link; with a scheme or a path it is.
                guard scheme || text[r].contains("/") else { return nil }
            } else {
                let tld = host.split(separator: ".").last.map(String.init) ?? ""
                // "This.is fine": TLDs that are English words count only with a scheme, `www.` or a path (youtu.be/…).
                let bare = tlds.contains(tld) && (!wordTLDs.contains(tld) || text[r].contains("/"))
                guard scheme || host.hasPrefix("www.") || bare || tld.hasPrefix("xn--") || shorteners.contains(host) else { return nil }
            }
            var raw = String(text[r])
            while let last = raw.last, ".,;:!?)»؛،".contains(last) { raw.removeLast() } // sentence punctuation after a link
            let end = text.index(r.lowerBound, offsetBy: raw.count)
            return Link(range: r.lowerBound..<end, host: host, url: scheme ? raw : "https://" + raw)
        }
    }

    private static let linkPattern = try! NSRegularExpression(
        pattern: #"(?<![\w@.-])(https?://)?((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:xn--[a-z0-9-]+|[a-z]{2,24}|\d{1,3}))(?::\d{2,5})?(?![\w@])(?:/[^\s]*)?"#,
        options: [.caseInsensitive])

    /// TLDs a host without a scheme must end in to count: common ones, Iran's, and the ones shorteners and phishing use.
    static let tlds: Set<String> = [
        "com", "net", "org", "ir", "co", "io", "me", "info", "biz", "xyz", "top", "site", "online", "link", "click", "app", "dev",
        "ly", "gd", "gl", "to", "cc", "at", "id", "im", "pw", "sh", "ws", "la", "li", "is", "ru", "su", "tk", "ml", "ga", "cf", "gq",
        "us", "uk", "de", "fr", "eu", "in", "tr", "ae", "live", "shop", "store", "club", "vip", "icu", "buzz", "cfd", "sbs", "rest",
        "fun", "space", "website", "tech", "pro", "mobi", "page", "today", "support", "help", "win", "bid", "loan", "work", "life",
        "world", "news", "ink", "one", "run", "fit", "cam", "gift", "cn", "ai", "tv", "fm", "ms", "ee", "cx", "nu", "be", "sa",
    ]

    static let wordTLDs: Set<String> = ["is", "in", "me", "to", "at", "be", "id", "im", "la", "li", "so", "no", "it", "us"]

    /// Link shorteners (the global ones from github.com/PeterDaveHello/url-shorteners, plus Iran's). Brand shorteners
    /// (youtu.be, amzn.to, wp.me) are left out: they only open their own service.
    static let shorteners: Set<String> = [
        "bit.ly", "bitly.com", "t.co", "t.ly", "tinyurl.com", "cutt.ly", "is.gd", "v.gd", "rb.gy", "goo.gl", "ow.ly", "shorturl.at",
        "shorturl.asia", "s.id", "tiny.cc", "tiny.one", "buff.ly", "rebrand.ly", "bl.ink", "j.mp", "tr.ee", "u.to", "qr.ae", "clck.ru",
        "cli.re", "lc.cx", "snip.ly", "kutt.it", "dub.sh", "ouo.io", "exe.io", "2u.pw", "urlz.fr", "tny.im", "zpr.io", "t2m.io",
        "hyperurl.co", "vo.la", "shorte.st", "adf.ly", "short.gy", "surl.li", "linkr.it", "x.gd", "gg.gg", "lnk.bio",
        "b2n.ir", "1ea.ir", "1o2.ir", "rizy.ir", "zurl.ir", "yun.ir", "plink.ir", "opizo.com", "link.ir", "kotah.ir",
    ]

    /// Names phishing hosts dress up as, with the domains that really belong to them.
    static let brands: [String: [String]] = [
        "shaparak": ["shaparak.ir"], "adliran": ["adliran.ir"], "sana": ["adliran.ir"], "mellat": ["bankmellat.ir"],
        "melli": ["bmi.ir"], "bmi": ["bmi.ir"], "sepah": ["banksepah.ir"], "saman": ["sb24.ir", "sb24.com"], "sep": ["sep.ir", "sep.shaparak.ir"],
        "tejarat": ["tejaratbank.ir"], "pasargad": ["bpi.ir"], "parsian": ["parsian-bank.ir"], "keshavarzi": ["bki.ir"], "maskan": ["bank-maskan.ir"],
        "refah": ["refah-bank.ir"], "eghtesad": ["enbank.ir"], "ansar": ["ansarbank.com"], "blu": ["blubank.com"],
        "tipax": ["tipaxco.com"], "digikala": ["digikala.com"], "snapp": ["snapp.ir", "snappfood.ir", "snapp.taxi"], "irancell": ["irancell.ir"],
        "hamrah": ["mci.ir"], "yaraneh": [], "sahamedalat": [], "edalat": [], "paypal": ["paypal.com"], "apple": ["apple.com"],
        "icloud": ["icloud.com"], "amazon": ["amazon.com"], "netflix": ["netflix.com"], "dhl": ["dhl.com", "dhl.de"], "fedex": ["fedex.com"],
        "ups": ["ups.com"], "usps": ["usps.com"], "google": ["google.com"], "microsoft": ["microsoft.com"], "whatsapp": ["whatsapp.com"],
        "instagram": ["instagram.com"], "telegram": ["telegram.org"],
    ]

    /// Why a host is risky, or nil.
    static func riskyHost(_ host: String) -> String? {
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if h.allSatisfy({ $0.isNumber || $0 == "." }) { return "ip host" }
        if h.split(separator: ".").contains(where: { $0.hasPrefix("xn--") }) { return "punycode host" }
        if shorteners.contains(h) { return "shortener" }
        // Lookalike: a brand's name as a word of the host (between dots and hyphens; digits standing in for letters count)
        // while the domain itself is someone else's: sep-bank.co, netf1ix-billing.com, paypal.com.secure-login.xyz.
        // The brand's own domains, and its name as the domain under any TLD (amazon.de, apple.co, paypal.me), are fine.
        if brands.values.contains(where: { $0.contains { h == $0 || h.hasSuffix("." + $0) } }) { return nil }
        let plain = String(h.map { c in ["0": "o", "1": "l", "3": "e", "5": "s", "4": "a"][c] ?? c })
        let labels = plain.split(separator: ".").map(String.init)
        // The registered name: the label before the TLD, or before "co.uk"-style second levels.
        let second: Set<String> = ["co", "com", "org", "net", "ac", "gov", "edu"]
        let at = labels.count >= 3 && second.contains(labels[labels.count - 2]) && labels.last!.count == 2 ? labels.count - 3 : labels.count - 2
        let domain = at >= 0 ? labels[at] : plain
        let words = labels.flatMap { $0.split(separator: "-").map(String.init) }
        for brand in brands.keys where words.contains(brand) && domain != brand { return "lookalike host" }
        return nil
    }

    // MARK: wording

    /// Kinds of wording found: prize, payment, urgency, blocked. Persian matched with spaces removed, so ZWNJ, a space or
    /// nothing between the parts of a word all match.
    static func wording(_ text: String) -> [String] {
        let squeezed = text.filter { !$0.isWhitespace }
        return words.compactMap { kind, english, persian in
            let en = english.contains { phrase in text.range(of: #"\b"# + phrase + #"\b"#, options: .regularExpression) != nil }
            let fa = persian.contains { squeezed.contains(normalise($0).filter { !$0.isWhitespace }) } // the lists normalised too (آ → ا)
            return en || fa ? kind : nil
        }
    }

    /// English phrases are regular expressions inside word boundaries; Persian ones plain, written normalised (ی ک, ASCII digits).
    /// Sources: UCI SMS Spam Collection's categories, MotmaenBash's list of Iranian lures, Homa's and Semnan's word lists.
    static let words: [(String, [String], [String])] = [
        ("prize", ["you(?:'ve| have)? won", "winner", "congratulations", "prize", "reward", "gift card", "free gift", "lottery",
                   "claim (?:your|now|it)", "selected (?:for|to)", "jackpot", "voucher", "free (?:gb|data|iphone|entry)"],
                  ["جایزه", "برنده", "قرعه کشی", "هدیه", "تبریک", "شانس", "رایگان", "کد تخفیف", "تخفیف ویژه", "سهام عدالت"]),
        ("payment", ["pay", "payment", "fee", "toll", "refund", "unpaid", "outstanding", "overdue", "customs", "charges?",
                     "debt", "deposit", "billing", "tax rebate"],
                    ["پرداخت", "واریز", "هزینه", "جریمه", "خلافی", "بدهی", "یارانه", "عوارض", "بازپرداخت", "گمرک", "عودت وجه", "شارژ رایگان"]),
        ("urgency", ["urgent", "immediately", "within \\d+ ?(?:hours?|hrs?|days?|minutes?)", "final (?:notice|reminder|warning)",
                     "last (?:chance|attempt|warning)", "act now", "expires?", "expiring", "today only", "asap", "right away", "now or"],
                    ["فوری", "هم اکنون", "همین حالا", "همین الان", "فقط امروز", "مهلت", "آخرین فرصت", "هرچه سریعتر", "ظرف 24", "تا 24 ساعت",
                     "24 ساعت", "48 ساعت", "اخطار", "قطع خواهد"]),
        ("blocked", ["blocked", "suspended", "locked", "deactivated", "disabled", "restricted", "on hold", "unusual activity",
                     "verify your", "confirm your (?:details|identity|account|information)", "update your (?:details|information|account)",
                     "security alert", "account (?:has been|will be|is)"],
                    ["مسدود", "ابلاغیه", "احراز هویت", "تعلیق", "غیرفعال", "بروزرسانی اطلاعات", "به روز رسانی اطلاعات", "تایید هویت",
                     "پرونده", "شکایت", "سامانه ثنا", "اطلاعات کارت", "رمز دوم", "cvv2"]),
    ]
}
