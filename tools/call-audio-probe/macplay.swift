// macplay clip.wav letter "what": plays the clip once through the Mac's speaker at a known time and prints the two
// lines speech.py and trace.py read (`---- phase L: what`, `onset L wrote <ms> plays <ms>`; wall-clock ms of the Mac).
// `plays` is when the clip's first sample leaves the speaker: the scheduled host time plus the latency the output
// reports (1.2 ms on a MacBook Pro's speakers; the phones' own microphones heard it 11 and 36 ms after `plays`, so the
// true figure is at most ~10 ms later). Append the output to DIR/inject.log, with "near offset 0" in DIR/offsets.txt.
// Build: swiftc -O -o build/macplay macplay.swift
import AVFoundation

let a = CommandLine.arguments
guard a.count >= 4, let file = try? AVAudioFile(forReading: URL(fileURLWithPath: a[1])),
      let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
      (try? file.read(into: buf)) != nil else { print("usage: macplay clip.wav letter what"); exit(2) }
let engine = AVAudioEngine(), player = AVAudioPlayerNode()
engine.attach(player)
engine.connect(player, to: engine.mainMixerNode, format: buf.format)
do { try engine.start() } catch { print("engine: \(error)"); exit(1) }
var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
let ticks = { (s: Double) in UInt64(s * 1e9 * Double(tb.denom) / Double(tb.numer)) }
let now = mach_absolute_time(), wall = Date().timeIntervalSince1970 * 1000
let at = now + ticks(0.5)
let done = DispatchSemaphore(value: 0)
player.scheduleBuffer(buf, at: AVAudioTime(hostTime: at), options: [], completionCallbackType: .dataPlayedBack) { _ in done.signal() }
player.play()
let latency = max(player.outputPresentationLatency, engine.outputNode.presentationLatency) * 1000
print("---- phase \(a[2]): \(a[3])")
print(String(format: "  onset %@ wrote %.1f plays %.1f", a[2], wall + 500, wall + 500 + latency))
print(String(format: "  output latency %.1f ms, %.0f Hz", latency, engine.outputNode.outputFormat(forBus: 0).sampleRate))
fflush(stdout)
done.wait()
Thread.sleep(forTimeInterval: 0.3)
