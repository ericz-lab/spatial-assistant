// Spatial sounds of the props, synthesized here (no audio files): a bounce per kind of ball scaled by how hard it
// hit, a soft bop for balloons, dice clattering when they land or are tipped out, a muffled rattle loop while a
// dice set is shaken, and a wooden knock when the cup is set down. Short PCM buffers are written once at start
// (AudioBufferResource, visionOS 1+) and played from the prop's entity, which carries a SpatialAudioComponent, so
// each sound comes from where the thing is. Rate-limited: at most a few sounds at a time.

import AVFAudio
import Foundation
import RealityKit
import RoomCore

@MainActor
final class PropSound {
    enum Kind: Hashable { case bounce(BallVariant), bop, clatter, knock, lift }

    private var sounds: [Kind: [AudioBufferResource]] = [:]
    private var rattle: AudioBufferResource?
    private var recent: [TimeInterval] = []
    private var pick = 0
    private(set) var available = false

    init() {
        let rate = 44_100.0
        func make(_ samples: [Float], loop: Bool = false) -> AudioBufferResource? {
            guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)),
                  let ch = buf.floatChannelData?[0] else { return nil }
            buf.frameLength = AVAudioFrameCount(samples.count)
            for (i, s) in samples.enumerated() { ch[i] = s }
            return try? AudioBufferResource(buffer: buf, configuration: .init(shouldLoop: loop))
        }
        for v in BallVariant.allCases {
            sounds[.bounce(v)] = (0..<3).compactMap { make(Synth.bounce(v, seed: UInt64($0) + 1, rate: rate)) }
        }
        sounds[.bop] = (0..<3).compactMap { make(Synth.bop(seed: UInt64($0) + 11, rate: rate)) }
        sounds[.clatter] = (0..<4).compactMap { make(Synth.clatter(seed: UInt64($0) + 21, rate: rate)) }
        sounds[.knock] = (0..<2).compactMap { make(Synth.knock(seed: UInt64($0) + 31, rate: rate)) }
        sounds[.lift] = [make(Synth.lift(rate: rate))].compactMap { $0 }
        rattle = make(Synth.rattle(rate: rate), loop: true)
        available = !(sounds[.bop] ?? []).isEmpty
    }

    /// Give an entity a spatial audio emitter (once).
    static func prepare(_ e: Entity) {
        if e.components[SpatialAudioComponent.self] == nil {
            e.components.set(SpatialAudioComponent(gain: 0, directivity: .beam(focus: 0)))
        }
    }

    /// Play a one-shot from the entity; `strength` 0…1 sets the loudness (−30…0 dB).
    func play(_ kind: Kind, on e: Entity, strength: Double) {
        guard available, let list = sounds[kind], !list.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        recent = recent.filter { now - $0 < 0.5 }
        guard recent.count < 6 else { return }
        recent.append(now)
        Self.prepare(e)
        pick += 1
        let c = e.playAudio(list[pick % list.count])
        c.gain = 30 * (min(1, max(0.03, strength)) - 1)
    }

    /// Start the dice rattle loop on the entity; returns its controller.
    func startRattle(on e: Entity) -> AudioPlaybackController? {
        guard let rattle else { return nil }
        Self.prepare(e)
        let c = e.playAudio(rattle)
        c.gain = -8
        return c
    }
}

/// The synthesizers: damped resonances and filtered noise, a few milliseconds to a second long.
enum Synth {
    struct Rand {
        var s: UInt64
        mutating func next() -> Double {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        mutating func signed() -> Double { next() * 2 - 1 }
    }

    /// Adds a decaying sine (and a little pitch drop, like a struck shell) at time t0.
    static func ring(_ out: inout [Float], rate: Double, t0: Double, freq: Double, decay: Double, amp: Double, drop: Double = 0) {
        let start = Int(t0 * rate)
        let n = min(out.count - start, Int(decay * 7 * rate))
        guard n > 0 else { return }
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i) / rate
            let f = freq * (1 + drop * exp(-t / max(decay * 0.5, 1e-4)))
            phase += 2 * .pi * f / rate
            let attack = min(1, t / 0.0015)
            out[start + i] += Float(amp * attack * exp(-t / decay) * sin(phase))
        }
    }

    /// Adds a burst of noise through a one-pole low-pass and high-pass (cutoffs in Hz).
    static func noise(_ out: inout [Float], rate: Double, t0: Double, length: Double, decay: Double, amp: Double,
                      low: Double, high: Double, rng: inout Rand) {
        let start = Int(t0 * rate)
        let n = min(out.count - start, Int(length * rate))
        guard n > 0 else { return }
        let a = exp(-2 * .pi * low / rate), b = exp(-2 * .pi * high / rate)
        var lp = 0.0, hpIn = 0.0, hp = 0.0
        for i in 0..<n {
            let t = Double(i) / rate
            let x = rng.signed()
            lp = (1 - a) * x + a * lp
            hp = b * (hp + lp - hpIn)
            hpIn = lp
            let attack = min(1, t / 0.0008)
            out[start + i] += Float(amp * attack * exp(-t / decay) * hp)
        }
    }

    static func normalize(_ s: inout [Float], peak: Float = 0.8) {
        let m = s.map(abs).max() ?? 0
        guard m > 1e-6 else { return }
        for i in s.indices { s[i] *= peak / m }
        // Fade the very end so nothing clicks.
        let fade = min(s.count, 256)
        for i in 0..<fade { s[s.count - 1 - i] *= Float(i) / Float(fade) }
    }

    static func bounce(_ v: BallVariant, seed: UInt64, rate: Double) -> [Float] {
        var r = Rand(s: seed)
        let detune = 1 + 0.06 * r.signed()
        var s = [Float](repeating: 0, count: Int(0.45 * rate))
        switch v {
        case .soccer:
            ring(&s, rate: rate, t0: 0, freq: 105 * detune, decay: 0.035, amp: 1, drop: 0.5)
            ring(&s, rate: rate, t0: 0, freq: 430 * detune, decay: 0.012, amp: 0.35)
            noise(&s, rate: rate, t0: 0, length: 0.05, decay: 0.008, amp: 0.9, low: 2500, high: 200, rng: &r)
        case .basketball:
            // The ringing "pang" of a pumped-up rubber shell.
            ring(&s, rate: rate, t0: 0, freq: 120 * detune, decay: 0.05, amp: 1, drop: 0.4)
            ring(&s, rate: rate, t0: 0, freq: 280 * detune, decay: 0.09, amp: 0.45)
            ring(&s, rate: rate, t0: 0, freq: 575 * detune, decay: 0.06, amp: 0.2)
            noise(&s, rate: rate, t0: 0, length: 0.04, decay: 0.006, amp: 0.8, low: 3000, high: 300, rng: &r)
        case .beach:
            ring(&s, rate: rate, t0: 0, freq: 80 * detune, decay: 0.06, amp: 0.8, drop: 0.3)
            noise(&s, rate: rate, t0: 0, length: 0.09, decay: 0.02, amp: 1, low: 1800, high: 150, rng: &r)
        case .tennis:
            ring(&s, rate: rate, t0: 0, freq: 880 * detune, decay: 0.012, amp: 0.7)
            ring(&s, rate: rate, t0: 0, freq: 210 * detune, decay: 0.02, amp: 0.6)
            noise(&s, rate: rate, t0: 0, length: 0.03, decay: 0.005, amp: 1, low: 5000, high: 600, rng: &r)
        case .bouncy:
            ring(&s, rate: rate, t0: 0, freq: 1700 * detune, decay: 0.008, amp: 0.7)
            ring(&s, rate: rate, t0: 0, freq: 620 * detune, decay: 0.015, amp: 0.4)
            noise(&s, rate: rate, t0: 0, length: 0.02, decay: 0.003, amp: 0.8, low: 7000, high: 1000, rng: &r)
        }
        normalize(&s)
        return s
    }

    static func bop(seed: UInt64, rate: Double) -> [Float] {
        var r = Rand(s: seed)
        var s = [Float](repeating: 0, count: Int(0.25 * rate))
        ring(&s, rate: rate, t0: 0.004, freq: 150 * (1 + 0.08 * r.signed()), decay: 0.045, amp: 1, drop: 0.25)
        noise(&s, rate: rate, t0: 0, length: 0.08, decay: 0.025, amp: 0.25, low: 900, high: 120, rng: &r)
        normalize(&s, peak: 0.5)
        return s
    }

    /// Hard acrylic hitting a hard surface and each other: a few quick clicks dying away.
    static func clatter(seed: UInt64, rate: Double) -> [Float] {
        var r = Rand(s: seed)
        var s = [Float](repeating: 0, count: Int(0.5 * rate))
        var t = 0.0, amp = 1.0
        for _ in 0..<(5 + Int(r.next() * 5)) {
            ring(&s, rate: rate, t0: t, freq: 2600 + 1800 * r.next(), decay: 0.004, amp: amp * 0.6)
            noise(&s, rate: rate, t0: t, length: 0.012, decay: 0.002, amp: amp, low: 9000, high: 1800, rng: &r)
            t += 0.018 + 0.06 * r.next() * (1 + t * 4)
            amp *= 0.62 + 0.25 * r.next()
            if t > 0.42 { break }
        }
        normalize(&s, peak: 0.6)
        return s
    }

    /// Dice tumbling inside a closed cup, muffled, one second that loops seamlessly.
    static func rattle(rate: Double) -> [Float] {
        var r = Rand(s: 99)
        let n = Int(1.0 * rate)
        var s = [Float](repeating: 0, count: n)
        var t = 0.01
        while t < 0.97 {
            let a = 0.4 + 0.6 * r.next()
            ring(&s, rate: rate, t0: t, freq: 1400 + 1500 * r.next(), decay: 0.003, amp: a * 0.5)
            noise(&s, rate: rate, t0: t, length: 0.01, decay: 0.002, amp: a, low: 4500, high: 900, rng: &r)
            if r.next() < 0.25 { ring(&s, rate: rate, t0: t, freq: 240 + 80 * r.next(), decay: 0.008, amp: a * 0.5) }
            t += 0.015 + 0.035 * r.next()
        }
        let m = s.map(abs).max() ?? 1
        for i in s.indices { s[i] *= 0.6 / m }
        return s
    }

    /// The cup set down on the tray: a short hollow wooden knock.
    static func knock(seed: UInt64, rate: Double) -> [Float] {
        var r = Rand(s: seed)
        var s = [Float](repeating: 0, count: Int(0.2 * rate))
        ring(&s, rate: rate, t0: 0, freq: 330 * (1 + 0.05 * r.signed()), decay: 0.018, amp: 1)
        ring(&s, rate: rate, t0: 0, freq: 760, decay: 0.008, amp: 0.4)
        noise(&s, rate: rate, t0: 0, length: 0.03, decay: 0.004, amp: 0.6, low: 3500, high: 400, rng: &r)
        normalize(&s, peak: 0.6)
        return s
    }

    /// The cup lifted off the felt: a soft brush.
    static func lift(rate: Double) -> [Float] {
        var r = Rand(s: 77)
        var s = [Float](repeating: 0, count: Int(0.2 * rate))
        noise(&s, rate: rate, t0: 0, length: 0.16, decay: 0.05, amp: 1, low: 2500, high: 500, rng: &r)
        normalize(&s, peak: 0.35)
        return s
    }
}
