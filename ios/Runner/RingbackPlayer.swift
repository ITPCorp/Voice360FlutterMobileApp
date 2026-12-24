import AVFoundation

/// Ringing sound for an outgoing call (lib/services/ringback_tone.dart). Plays
/// inside the call's own audio session, so it follows the earpiece, speaker or
/// headset. It never activates, deactivates or reconfigures that session.
final class RingbackPlayer {
  private var player: AVAudioPlayer?

  func set(_ on: Bool) {
    player?.stop()
    player = nil
    guard on else { return }
    do {
      let p = try AVAudioPlayer(data: Self.wav)
      p.numberOfLoops = 29 // 3 minutes: the network ends an unanswered call long before.
      if !p.play() { NSLog("[Ringback] did not start") }
      player = p
    } catch {
      NSLog("[Ringback] \(error)")
    }
  }

  /// US ringing: 440 + 480 Hz, 2 s on, 4 s off. 16-bit mono WAV.
  static let wav: Data = {
    let rate = 16000
    let total = rate * 6, on = rate * 2, ramp = rate / 100
    var pcm = [Int16](repeating: 0, count: total)
    for i in 0..<on {
      let t = Double(i) / Double(rate)
      let edge = min(1.0, Double(min(i, on - i)) / Double(ramp))
      let v = sin(2 * .pi * 440 * t) + sin(2 * .pi * 480 * t)
      pcm[i] = Int16(v * 0.15 * edge * Double(Int16.max))
    }
    var d = Data()
    func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + total * 2)
    d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
    u32(rate); u32(rate * 2); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(total * 2)
    pcm.withUnsafeBytes { d.append(contentsOf: $0) }
    return d
  }()
}
