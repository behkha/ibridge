import CryptoKit
import Foundation

/// iPhone side of the interop check: the app's real Handshake, Framer and Deframer over stdin/stdout.
struct MemoryKey: StaticKey {
    let key = P256.KeyAgreement.PrivateKey()
    var publicKey: P256.KeyAgreement.PublicKey { key.publicKey }
    func agree(_ peer: P256.KeyAgreement.PublicKey) throws -> Data { Crypto.raw(try key.sharedSecretFromKeyAgreement(with: peer)) }
}

func log(_ s: String) { FileHandle.standardError.write(("IOS " + s + "\n").data(using: .utf8)!) }

let args = CommandLine.arguments
if args[1] == "parse" {
    guard case .qr(let key, let token, let name)? = PairingStart.parse(args[2]) else { log("ERROR unparseable"); exit(2) }
    log("parsed key \(key.count) bytes, token \(token.count) bytes, name \(name)"); exit(0)
}
let start: PairingStart = args[1] == "qr" ? PairingStart.parse(args[2])! : .code(args[2])
/// `qr <uri> bench`: after pairing, run PROTOCOL.md's `bench` over AUDIO records instead of the page check.
let benchMode = args.count > 3 && args[3] == "bench"
let benchN = 30
/// `qr <uri> packed`: the same page plain, then packed (PROTOCOL.md 5.1); both must hold the same.
let packedMode = args.count > 3 && args[3] == "packed"
var packedRecord = false
/// `qr <uri> extras`: the stage-2 fields (PROTOCOL.md 6): `status` storage/net/dnd, a contacts item's dates and note, then `ring` → `ringing` both ways.
let extrasMode = args.count > 3 && args[3] == "extras"
var status: [String: Any]?
var ringingSeen: [Bool] = []
func fail(_ s: String) -> Never { log("ERROR \(s)"); exit(2) }
var plainPage: NSDictionary?
var benchGot = 0
var lastSeq = -1
let h = Handshake(identity: MemoryKey(), myName: "iPhone 15")
var framer = Framer()
var deframer = Deframer()
let out = FileHandle.standardOutput
let input = FileHandle.standardInput

func send(_ packet: Data) {
    for c in framer.split(packet, chunkSize: 20) {
        out.write(Data([UInt8(c.count >> 8), UInt8(c.count & 0xFF)]) + c)
    }
}

func readExactly(_ n: Int) -> Data? {
    var d = Data()
    while d.count < n {
        let part = input.readData(ofLength: n - d.count)
        if part.isEmpty { return nil }
        d += part
    }
    return d
}

func handle(_ events: [Handshake.Event]) {
    for e in events {
        switch e {
        case .send(let p): send(p)
        case .paired(let peer): log("paired with \(peer.name)")
        case .live:
            log("live")
            if benchMode { send(try! h.seal(["t": "bench", "n": benchN, "size": 60])!) }
            else if extrasMode { send(try! h.seal(["t": "sync", "kind": "contacts", "cursor": NSNull(), "limit": 200])!) }
            else { send(try! h.seal(["t": "sync", "kind": "sms", "cursor": NSNull(), "limit": 200])!) }
        case .message(let m):
            log("got \(m["t"] ?? "?")")
            if m["t"] as? String == "status" { status = m }
            if extrasMode, m["t"] as? String == "page" {
                guard let item = (m["items"] as? [[String: Any]])?.first, (m["items"] as? [Any])?.count == 1 else { fail("contacts page") }
                let dates = (item["dates"] as? [[String: Any]] ?? []).map { "\($0["d"] ?? "-") \($0["kind"] ?? "-") \($0["label"] ?? "-")" }
                let want = ["1990-05-12 birthday -", "--03-04 anniversary -", "1985-12-24 other Name day", "--07-01 birthday -", "2001-02-03 other Name day"]
                guard dates == want else { fail("dates \(dates)") }
                guard let note = item["note"] as? String, (1999...2000).contains(note.utf16.count), !note.contains("\u{FFFD}"), !note.contains("?"), note.hasPrefix("یادداشت 😀") else {
                    fail("note \((item["note"] as? String)?.utf16.count ?? -1) units")
                }
                log("contacts item: \(dates.count) dates, note \(note.utf16.count) UTF-16 units")
                send(try! h.seal(["t": "ring", "on": true])!)
                return
            }
            if extrasMode, m["t"] as? String == "ringing" {
                ringingSeen.append(m["on"] as? Bool ?? false)
                if ringingSeen == [true] { send(try! h.seal(["t": "ring", "on": false])!); return }
                guard ringingSeen == [true, false] else { fail("ringing \(ringingSeen)") }
                guard let st = status, let storage = st["storage"] as? [String: Any], let free = storage["free"] as? Int64, let total = storage["total"] as? Int64,
                      free > 0, free <= total, ["wifi", "cell", "none"].contains(st["net"] as? String ?? ""), st["dnd"] is Bool else { fail("status \(status ?? [:])") }
                log("status: storage \(free)/\(total), net \(st["net"]!), dnd \(st["dnd"]!)")
                log("OK extras"); exit(0)
            }
            if m["t"] as? String == "page" {
                let items = m["items"] as? [[String: Any]] ?? []
                guard items.count == 40 else { log("ERROR page had \(items.count) items"); exit(2) }
                if packedMode {
                    guard let plain = plainPage else {
                        plainPage = m as NSDictionary
                        send(try! h.seal(["t": "sync", "kind": "sms", "cursor": NSNull(), "limit": 200, "z": true])!)
                        return
                    }
                    guard plain == m as NSDictionary, packedRecord else { log("ERROR packed page: same \(plain == m as NSDictionary), packed \(packedRecord)"); exit(2) }
                }
                send(try! h.seal(["t": "ping"])!)
            }
            if m["t"] as? String == "pong" { log("OK"); exit(0) }
            if m["t"] as? String == "bench.done" {
                guard benchGot == benchN, m["n"] as? Int == benchN else { log("ERROR bench.done n=\(m["n"] ?? "?") after \(benchGot) in"); exit(2) }
                log("OK bench \(benchN) each way"); exit(0)
            }
        case .audio(let plain):
            guard benchMode, plain.count == 3 + 60, plain[0] == 0 else { log("ERROR unexpected AUDIO \(plain.count) bytes"); exit(2) }
            let seq = Int(plain[1]) << 8 | Int(plain[2])
            guard seq > lastSeq else { log("ERROR AUDIO seq \(seq) after \(lastSeq)"); exit(2) }
            lastSeq = seq
            benchGot += 1
            if benchGot == benchN {
                for i in 0..<benchN { send(try! h.sealAudio(Data([0, UInt8(i >> 8), UInt8(i & 0xFF)]) + Data(repeating: 7, count: 60))!) }
            }
        }
    }
}

do {
    handle(try h.startPairing(start))
    while let len = readExactly(2) {
        let n = Int(len[0]) << 8 | Int(len[1])
        guard let chunk = readExactly(n) else { break }
        if let packet = try deframer.feed(chunk) {
            if plainPage != nil { packedRecord = packet.count < 4_000 } // the plain page is over 10 KB
            handle(try h.receive(packet))
        }
    }
    log("ERROR closed early")
    exit(2)
} catch {
    log("ERROR \(error)")
    exit(2)
}
