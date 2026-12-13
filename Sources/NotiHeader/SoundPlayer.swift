import AppKit
import Foundation
import NotiCore

enum SoundPlayer {
    static let customChimes: [(id: String, label: String)] = [
        ("BellLong",    "清脆双音"),
        ("ChimeLong",   "柔和三和弦"),
        ("CrystalPing", "水晶清鸣"),
        ("WarmChord",   "温暖和弦"),
    ]

    static let systemSounds = [
        "BellLong", "ChimeLong", "CrystalPing", "WarmChord",
        "Hero", "Glass", "Funk", "Submarine", "Ping", "Pop", "Sosumi", "Blow", "Tink", "Bottle", "Purr", "Frog", "Morse", "Basso"
    ]

    static func isCustomChime(_ name: String) -> Bool {
        customChimes.contains { $0.id == name }
    }

    static func displayName(for name: String, lang: AppLanguage = .zh) -> String {
        switch name {
        case "BellLong":    return L("清脆双音（可调时长）", "Crisp Bell (Adjustable)", lang: lang)
        case "ChimeLong":   return L("柔和三和弦（可调时长）", "Soft Triad (Adjustable)", lang: lang)
        case "CrystalPing": return L("水晶清鸣（可调时长）", "Crystal Ping (Adjustable)", lang: lang)
        case "WarmChord":   return L("温暖和弦（可调时长）", "Warm Chord (Adjustable)", lang: lang)
        default:            return name
        }
    }

    static func shortLabel(for id: String, lang: AppLanguage = .zh) -> String {
        switch id {
        case "BellLong":    return L("清脆双音", "Crisp Bell", lang: lang)
        case "ChimeLong":   return L("柔和三和弦", "Soft Triad", lang: lang)
        case "CrystalPing": return L("水晶清鸣", "Crystal", lang: lang)
        case "WarmChord":   return L("温暖和弦", "Warm Chord", lang: lang)
        default:            return id
        }
    }

    @MainActor
    private static var pendingRepeats: [DispatchWorkItem] = []

    @MainActor
    private static var synthesizedCache: [String: Data] = [:]

    /// Retain playing NSSound instances so ARC never cuts off playback early.
    @MainActor
    private static var activeSounds: [NSSound] = []

    @MainActor
    static func play(for kind: EventKind, config: AppConfig) {
        guard config.soundEnabled else { return }
        switch kind {
        case .working:
            guard config.workingSoundEnabled else { return }
            play(named: config.workingSoundName, volume: Float(config.workingSoundVolume), duration: 1.0, repeatCount: 1)
        case .completed:
            let count = max(1, min(3, config.completedSoundRepeat))
            play(
                named: config.soundName,
                volume: Float(config.completedSoundVolume),
                duration: config.completedSoundDuration,
                repeatCount: count
            )
        case .attention, .error:
            play(named: config.attentionSoundName, volume: Float(config.completedSoundVolume), duration: 1.6, repeatCount: 1)
        case .info:
            play(named: config.soundName, volume: Float(min(0.7, config.completedSoundVolume)), duration: 1.5, repeatCount: 1)
        case .cancelled, .ignore:
            return
        }
    }

    @MainActor
    static func play(named name: String, volume: Float = 1.0, duration: Double = 2.0, repeatCount: Int = 1) {
        guard !name.isEmpty else { return }
        let count = max(1, min(3, repeatCount))
        cancelPendingRepeats()
        let actualDuration = playOnce(named: name, volume: volume, duration: duration)
        guard count > 1 else { return }

        let gap = max(0.75, min(1.8, actualDuration * 0.80))
        for i in 1..<count {
            let work = DispatchWorkItem {
                _ = playOnce(named: name, volume: volume, duration: duration)
            }
            pendingRepeats.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + gap * Double(i), execute: work)
        }
    }

    @MainActor
    private static func cancelPendingRepeats() {
        for work in pendingRepeats { work.cancel() }
        pendingRepeats.removeAll()
    }

    @MainActor
    @discardableResult
    private static func playOnce(named name: String, volume: Float, duration: Double) -> TimeInterval {
        let clamped = max(0.0, min(1.0, volume))
        activeSounds.removeAll { !$0.isPlaying }
        if let wav = customSoundData(named: name, duration: duration), let sound = NSSound(data: wav) {
            sound.volume = clamped
            sound.play()
            activeSounds.append(sound)
            return sound.duration > 0 ? sound.duration : duration
        }
        if let base = NSSound(named: NSSound.Name(name)) {
            let sound = (base.copy() as? NSSound) ?? base
            sound.stop()
            sound.volume = clamped
            sound.play()
            activeSounds.append(sound)
            return sound.duration > 0 ? sound.duration : 1.0
        } else {
            NSSound.beep()
            return 0.8
        }
    }

    // MARK: - Built-in duration-aware resonant chimes (pure PCM WAV, zero external assets)

    private struct BellNote {
        let start: Double   // seconds
        let freq: Double    // Hz
        let gain: Double    // 0...1
        let decayRatio: Double // multiplier relative to remaining tail
    }

    @MainActor
    private static func customSoundData(named name: String, duration rawDuration: Double) -> Data? {
        let dur = max(0.8, min(3.5, (rawDuration * 10.0).rounded() / 10.0))
        let cacheKey = "\(name):\(Int((dur * 10).rounded()))"
        if let hit = synthesizedCache[cacheKey] { return hit }

        let notes: [BellNote]
        switch name {
        case "BellLong":
            // Crisp two-note desk chime (G5 -> D6) with clean tail.
            notes = [
                BellNote(start: 0.00, freq: 783.99,  gain: 0.44, decayRatio: 0.42), // G5
                BellNote(start: 0.14, freq: 1174.66, gain: 0.48, decayRatio: 0.56), // D6
            ]
        case "ChimeLong":
            // Gentle 3-note ascending C-major marimba/bell triad (C5 -> E5 -> G5).
            notes = [
                BellNote(start: 0.00, freq: 523.25, gain: 0.36, decayRatio: 0.44), // C5
                BellNote(start: 0.11, freq: 659.25, gain: 0.38, decayRatio: 0.48), // E5
                BellNote(start: 0.22, freq: 783.99, gain: 0.42, decayRatio: 0.56), // G5
            ]
        case "CrystalPing":
            // Single bright crystal bell (A5 + soft octave shimmer).
            notes = [
                BellNote(start: 0.00, freq: 880.00,  gain: 0.50, decayRatio: 0.54), // A5
                BellNote(start: 0.00, freq: 1760.00, gain: 0.18, decayRatio: 0.30), // A6 shimmer
            ]
        case "WarmChord":
            // Full simultaneous warm electric-piano major-7th chord (F4+A4+C5+E5).
            notes = [
                BellNote(start: 0.00, freq: 349.23, gain: 0.34, decayRatio: 0.55), // F4
                BellNote(start: 0.01, freq: 440.00, gain: 0.32, decayRatio: 0.52), // A4
                BellNote(start: 0.02, freq: 523.25, gain: 0.34, decayRatio: 0.50), // C5
                BellNote(start: 0.03, freq: 659.25, gain: 0.28, decayRatio: 0.46), // E5
            ]
        default:
            return nil
        }

        let wav = synthesizeBellWAV(duration: dur, notes: notes)
        if synthesizedCache.count > 24 { synthesizedCache.removeAll() }
        synthesizedCache[cacheKey] = wav
        return wav
    }

    private static func synthesizeBellWAV(duration: Double, notes: [BellNote], sampleRate: Int = 44100) -> Data {
        let totalSamples = Int(duration * Double(sampleRate))
        var samples = [Double](repeating: 0.0, count: totalSamples)
        let twoPi = 2.0 * Double.pi
        let fadeOutSamples = Int(min(0.18, duration * 0.14) * Double(sampleRate))

        for note in notes {
            let startIdx = max(0, Int(note.start * Double(sampleRate)))
            let remain = max(0.35, duration - note.start)
            let tau = remain * note.decayRatio
            for i in startIdx..<totalSamples {
                let t = Double(i - startIdx) / Double(sampleRate)
                let attack = 1.0 - exp(-t / 0.006)
                let env1 = exp(-t / tau)
                let env2 = exp(-t / (tau * 0.48))
                let env3 = exp(-t / (tau * 0.24))
                let env4 = exp(-t / (tau * 0.15))

                let tone =
                    0.62 * env1 * sin(twoPi * note.freq * t) +
                    0.24 * env2 * sin(twoPi * note.freq * 2.0 * t) +
                    0.09 * env3 * sin(twoPi * note.freq * 3.0 * t) +
                    0.05 * env4 * sin(twoPi * note.freq * 4.006 * t)

                samples[i] += note.gain * attack * tone
            }
        }

        let peak = samples.reduce(0.0) { max($0, abs($1)) }
        let norm = peak > 0.001 ? min(0.88 / peak, 1.35) : 1.0

        var pcm = Data(capacity: totalSamples * 2)
        for i in 0..<totalSamples {
            var v = samples[i] * norm
            if i >= totalSamples - fadeOutSamples {
                let rem = Double(totalSamples - i) / Double(fadeOutSamples)
                v *= rem * rem
            }
            let clamped = max(-1.0, min(1.0, v))
            var int16 = Int16(clamped * 32767.0).littleEndian
            pcm.append(Data(bytes: &int16, count: 2))
        }

        let dataSize = UInt32(pcm.count)
        let riffSize = 36 + dataSize
        let sr = UInt32(sampleRate)
        let byteRate = sr * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16

        var wav = Data(capacity: 44 + pcm.count)
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(&wav, riffSize)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(&wav, UInt32(16))
        appendLE(&wav, UInt16(1))
        appendLE(&wav, UInt16(1))
        appendLE(&wav, sr)
        appendLE(&wav, byteRate)
        appendLE(&wav, blockAlign)
        appendLE(&wav, bitsPerSample)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(&wav, dataSize)
        wav.append(pcm)
        return wav
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        data.append(Data(bytes: &le, count: MemoryLayout<T>.size))
    }
}
