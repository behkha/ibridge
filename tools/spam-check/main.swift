import Foundation

// Runs the iPhone's spam scorer (ios/iBridge/Model/Spam.swift) over realistic texts and checks what must never fail.
// Not a test suite: one script, run by hand or in CI.  tools/spam-check/run.sh
//
// Invariants, checked on every text below and on three changed copies of it:
//   1. A text with a one-time code is never flagged (the copy marked `code`).
//   2. A contact is never flagged (the copy marked `contact`).
//   3. Wording alone never flags: the copy with every link taken out is never flagged.
//   4. A chat the user wrote in is never flagged, nor is an outgoing text.
//   5. A link alone never flags, whoever sends it: a text whose only reason is a link is never flagged.

struct Sample {
    enum Label { case spam, ok }
    var label: Label
    var sender: String
    var body: String
    var contact = false
    var code = false
    var wrote = false
}

let s = Sample.Label.spam, o = Sample.Label.ok
let samples: [Sample] = [
    // Bank and service one-time codes (Android marks them with `code`).
    Sample(label: o, sender: "+98200030", body: "رمز پویا: 482913\nمبلغ: 1,250,000 ریال\nبانک ملت\nمهلت: 2 دقیقه", code: true),
    Sample(label: o, sender: "9890001", body: "کد تایید شما در سامانه ثنا: 551209", code: true),
    Sample(label: o, sender: "SAMAN", body: "رمز یکبار مصرف ۷۳۱۰۲۴ برای پرداخت ۲۵۰٬۰۰۰ تومان در فروشگاه دیجی‌کالا. https://sb24.ir", code: true),
    Sample(label: o, sender: "Google", body: "G-482913 is your Google verification code.", code: true),
    Sample(label: o, sender: "+15005550006", body: "Your Uber code: 4821. Never share this code. Reply STOP ASAP to unsubscribe", code: true),
    Sample(label: o, sender: "30004505", body: "Your login code is 482913. Do not share it with anyone.", code: true),
    Sample(label: o, sender: "Telegram", body: "Telegram code: 72031\nYou can also tap on this link to log in: https://t.me/login/72031", code: true),
    // Banks and services without a code, from short codes and names.
    Sample(label: o, sender: "+98200030", body: "بانک ملت\nواریز: 12,000,000 ریال\nمانده: 48,210,000\n1403/09/12-14:07"),
    Sample(label: o, sender: "BMI", body: "برداشت 450,000 ریال از حساب 0101****2210. مانده 3,120,000 ریال"),
    Sample(label: o, sender: "2000123", body: "مرسوله پستی شما با کد رهگیری 682340119200 تحویل داده شد. پیگیری: post.ir/track"),
    Sample(label: o, sender: "Tipax", body: "بسته شما امروز بین ۱۶ تا ۱۹ تحویل می‌شود. پیگیری: tipaxco.com/t/88213"),
    Sample(label: o, sender: "Digikala", body: "سفارش 4482103 ارسال شد. جزئیات سفارش: https://www.digikala.com/profile/orders/"),
    Sample(label: o, sender: "Snapp", body: "سفر شما به پایان رسید. مبلغ 185,000 تومان. رسید: https://snapp.ir/r/a8c2"),
    Sample(label: o, sender: "Irancell", body: "مشترک گرامی، بسته اینترنت شما تا 2 روز دیگر به پایان می‌رسد. خرید بسته: *555#"),
    Sample(label: o, sender: "DHL", body: "Your DHL parcel 4471230098 will be delivered today between 13:00 and 17:00. Track: https://www.dhl.com/track?id=4471230098"),
    Sample(label: o, sender: "AmazonDE", body: "Your package was delivered. Track at amzn.to/3kP0x2"),
    Sample(label: o, sender: "+4915112345678", body: "Hi, this is the dentist's office: reminder of your appointment Tue 10:30. Reply YES to confirm."),
    Sample(label: o, sender: "1000666", body: "قبض گاز شما به مبلغ 210,000 ریال صادر شد. مهلت پرداخت 1403/10/01"),
    // Friends and family, as contacts or in chats the user wrote in.
    Sample(label: o, sender: "+989121110001", body: "اینو ببین 😂 https://www.instagram.com/reel/C9xk2", contact: true),
    Sample(label: o, sender: "+989121110003", body: "Sent the invoice, pay when you can: https://bit.ly/inv-reza", contact: true),
    Sample(label: o, sender: "+989121110005", body: "Here's the place for Thursday maps.app.goo.gl/x8Kq2", wrote: true),
    Sample(label: o, sender: "+989121110002", body: "ناهار خوردی؟ وقت کردی زنگ بزن", contact: true),
    Sample(label: o, sender: "+989351234567", body: "Urgent!! call me now, my phone is about to die", contact: true),
    Sample(label: o, sender: "+989121234567", body: "سلام، من علی‌ام از کلاس زبان. شماره‌مو ذخیره کن"),
    Sample(label: o, sender: "+989121234567", body: "Did you get the prize money from the tournament? Congratulations again!"),
    // Strangers with harmless links: a link alone never flags.
    Sample(label: o, sender: "+989101112233", body: "Hey it's Sam from the flat viewing, the listing is https://divar.ir/v/apt-21"),
    Sample(label: o, sender: "+4917612345678", body: "Here's the recording from the meeting: youtu.be/dQw4w9WgXcQ"),
    Sample(label: o, sender: "+4917698765432", body: "The lamp I'm selling: https://www.amazon.de/dp/B0C1X2Y3Z4 and the shop is at maps.google.co.uk/?q=lamp"),
    Sample(label: o, sender: "+989128887766", body: "Pay me back at paypal.me/ali or bank transfer, the receipt is on apple.co/3xY. Email john.me@gmail.com"),
    Sample(label: o, sender: "+989123331122", body: "Rent is 1.200.000.000/month. This.is fine, see postbank.ir/branches"),
    // Iranian phishing and prize spam.
    Sample(label: s, sender: "+989000412233", body: "Your parcel is held at customs. Pay the fee today: bit.ly/3xPost"),
    Sample(label: s, sender: "+989300771204", body: "Your bank card is blocked. Confirm your details at sep-bank.co/verify"),
    Sample(label: s, sender: "WINNER-IR", body: "Congratulations! You won 50 GB of data. Claim within 24 hours: t.ly/gift"),
    Sample(label: s, sender: "+989017739021", body: "ابلاغیه الکترونیک قضایی برای شما صادر شده است. جهت مشاهده پرونده وارد شوید: adliran-sana.xyz"),
    Sample(label: s, sender: "+989917702144", body: "مشترک گرامی یارانه شما به دلیل عدم احراز هویت مسدود شد. ثبت اطلاعات: yaraneh-sabt.ir"),
    Sample(label: s, sender: "09031234567", body: "تبریک! شما برنده قرعه‌کشی ۵۰ میلیون تومانی شدید. برای دریافت جایزه هم‌اکنون وارد شوید: https://b2n.ir/x81k"),
    Sample(label: s, sender: "+989385550192", body: "واریز سود سهام عدالت. تا ۲۴ ساعت مهلت دارید: http://185.44.12.9/sahm"),
    Sample(label: s, sender: "+989214448833", body: "جریمه رانندگی پرداخت نشده دارید. پرداخت فوری: khalafi-pay.top"),
    Sample(label: s, sender: "+989198877665", body: "کارت بانکی شما مسدود شده است. برای رفع مسدودی اطلاعات کارت را وارد کنید https://xn--mellt-bank-4qb.com"),
    Sample(label: s, sender: "+989123330011", body: "شارژ رایگان ۵۰ هزار تومانی هدیه همراه اول! همین حالا دریافت کنید: rb.gy/k2m9"),
    Sample(label: s, sender: "5000201", body: "تخفیف ویژه ۷۰٪ فقط امروز! خرید از cutt.ly/sale70"),
    // English phishing and prize spam.
    Sample(label: s, sender: "+14155550123", body: "USPS: Your package could not be delivered due to an unpaid fee of $1.99. Update now: usps-redeliver.info/track"),
    Sample(label: s, sender: "+447700900123", body: "Your Netflix account has been suspended. Verify your payment details: netf1ix-billing.com/login"),
    Sample(label: s, sender: "+12025550147", body: "Final notice: unpaid toll balance $6.99. Pay within 12 hours to avoid a fine: https://ezpass-tolls.click/pay"),
    Sample(label: s, sender: "+12025550190", body: "Apple ID locked due to unusual activity. Unlock: http://apple-id-support.help"),
    Sample(label: s, sender: "PrizeDesk", body: "You have won a £1000 gift card! Claim now: tinyurl.com/claim-gift"),
    Sample(label: s, sender: "+12025550133", body: "Hi mum, I lost my phone, this is my new number. Can you pay a bill for me urgently? Details at tiny.cc/mum-pay"),
    Sample(label: s, sender: "+12025550111", body: "Bank alert: we detected a sign in from a new device. If this wasn't you, secure your account: http://45.77.1.30/secure"),
    // Spam that slips through by design (no link, or not enough signs).
    Sample(label: s, sender: "+989121119999", body: "برنده جایزه شدی! برای دریافت با این شماره تماس بگیر"),
    Sample(label: s, sender: "+12025550100", body: "Congratulations! You won a cruise. Call 1-800-555-0199 now to claim."),
]

var flagged = 0, mismatches: [String] = [], broken: [String] = []
func line(_ x: Sample, _ sc: Spam.Score, _ f: Bool) -> String {
    let tag = f ? "FLAG" : "  ok"
    let want = x.label == .spam ? "spam" : "ok"
    let gate = [x.contact ? "contact" : nil, x.code ? "code" : nil, x.wrote ? "wrote" : nil].compactMap { $0 }.joined(separator: ",")
    let body = x.body.replacingOccurrences(of: "\n", with: " ")
    return "\(tag) \(String(sc.points).padding(toLength: 2, withPad: " ", startingAt: 0)) want \(want.padding(toLength: 4, withPad: " ", startingAt: 0)) \(x.sender.padding(toLength: 15, withPad: " ", startingAt: 0)) [\(sc.reasons.joined(separator: " "))\(gate.isEmpty ? "" : " | gate: " + gate)] \(body.prefix(70))"
}

for x in samples {
    let input = Spam.Input(sender: x.sender, body: x.body, fromContact: x.contact, hasCode: x.code, userWrote: x.wrote)
    let sc = Spam.score(sender: x.sender, body: x.body)
    let f = Spam.check(input)
    if f { flagged += 1 }
    print(line(x, sc, f))
    if Set(sc.reasons).isSubset(of: ["link"]), f { broken.append("a link alone flagged: \(x.body)") }
    if f != (x.label == .spam) { mismatches.append("\(f ? "flagged, labelled ok" : "missed, labelled spam"): \(x.body.prefix(60))") }

    // The invariants, on changed copies of every text.
    var c = input; c.fromContact = true
    if Spam.check(c) { broken.append("contact flagged: \(x.body)") }
    c = input; c.hasCode = true
    if Spam.check(c) { broken.append("one-time code flagged: \(x.body)") }
    c = input; c.userWrote = true
    if Spam.check(c) { broken.append("chat the user wrote in flagged: \(x.body)") }
    c = input; c.incoming = false
    if Spam.check(c) { broken.append("outgoing text flagged: \(x.body)") }
    var stripped = Spam.normalise(x.body)
    for l in Spam.links(in: stripped).reversed() { stripped.replaceSubrange(l.range, with: " ") }
    c = input; c.body = stripped; c.fromContact = false; c.hasCode = false; c.userWrote = false
    if Spam.check(c) { broken.append("wording alone flagged: \(stripped)") }
    if !Spam.links(in: Spam.normalise(stripped)).isEmpty { broken.append("a link survived stripping: \(stripped)") }
}

print("\n\(samples.count) texts, \(flagged) flagged; \(samples.filter { $0.label == .spam }.count) labelled spam")
print(mismatches.isEmpty ? "label mismatches: none" : "label mismatches (reported, not failures):\n  " + mismatches.joined(separator: "\n  "))
if broken.isEmpty {
    print("invariants: hold on all \(samples.count) texts and 5 changed copies of each")
} else {
    print("INVARIANTS BROKEN:\n  " + broken.joined(separator: "\n  "))
    exit(1)
}
