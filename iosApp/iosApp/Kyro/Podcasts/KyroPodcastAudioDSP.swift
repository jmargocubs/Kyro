#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

// Build 145: podcast audio processing. Runs inside an MTAudioProcessingTap on
// AVPlayer's own audio (see KyroPodcastAudioTap), so the playback engine is
// unchanged. Every stage is bounded: no allocation, locks or Foundation calls
// in `process`, and gain is always limited below full scale.
//
// - Voice Boost: 90 Hz high-pass, +3 dB presence at 2.8 kHz, a 3:1 compressor
//   above -24 dBFS with makeup gain.
// - Volume Normalization: a slow, gated loudness follower toward -20 dBFS RMS,
//   at most -6…+12 dB, changing no faster than 1.5 dB per second.
// - Silence metering for Trim Silence: blocks quieter than an absolute and a
//   speech-relative threshold count as silence. Trim Silence never removes
//   audio; the player briefly raises its pitch-preserving rate during long
//   silences and returns to normal speed as soon as sound resumes.
// - A peak limiter at -1 dBFS and a hard clamp keep output from clipping.

enum PodcastTrimSilence: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, gentle, standard
    var id: String { rawValue }
    var title: String { self == .off ? "Off" : self == .gentle ? "Gentle" : "Standard" }
    /// Silence that must last before speeding up.
    var minimumSilence: Double { self == .gentle ? 1.0 : 0.6 }
    /// Rate multiplier during silence, on top of the listener's speed.
    var factor: Double { self == .gentle ? 1.6 : 2.5 }

    /// Build 161: live Trim Silence is suspended. Changing AVPlayer's rate
    /// mid-playback drops about 110–180 ms of audio and can click; the return
    /// to normal speed always lands on the first word after a pause, which
    /// listeners heard as frequent brief dropouts. Measured on the real
    /// AVPlayer + tap pipeline (timeDomain and spectral alike); with Trim
    /// Silence off the same audio had no dropouts. The saved setting is kept so
    /// a dropout-free method can bring it back.
    static let isSuspended = true
}

enum PodcastAudioPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard, enhancedVoice, custom
    var id: String { rawValue }
    var title: String { self == .standard ? "Standard" : self == .enhancedVoice ? "Enhanced Voice" : "Custom" }

    /// The preset a set of switches matches.
    static func matching(_ profile: PodcastAudioProfile) -> Self {
        if profile == .standard { return .standard }
        if profile == .enhancedVoice { return .enhancedVoice }
        return .custom
    }
}

/// What actually processes audio for one episode.
struct PodcastAudioProfile: Equatable, Sendable {
    var trimSilence: PodcastTrimSilence = .off
    var voiceBoost = false
    var normalize = false

    static let standard = Self()
    static let enhancedVoice = Self(trimSilence: .gentle, voiceBoost: true, normalize: true)

    /// Voice Boost, normalization and silence metering need the audio tap.
    var needsTap: Bool { voiceBoost || normalize || trimSilence != .off }

    /// What playback actually applies (Build 161: Trim Silence suspended).
    var forPlayback: Self {
        var value = self
        if PodcastTrimSilence.isSuspended { value.trimSilence = .off }
        return value
    }
}

/// Tap parameters, written by the main thread and read on the audio thread.
/// Plain word-sized values only.
struct PodcastAudioParameters: Equatable, Sendable {
    var voiceBoost = false
    var normalize = false
    var meterSilence = false
}

/// Measurements published from the audio thread.
struct PodcastAudioMeter: Equatable, Sendable {
    var level: Float = -120          // last block, dBFS RMS
    var silentFor: Double = 0        // seconds of continuous silence
    var normalizationGain: Float = 0 // dB
    var peak: Float = 0              // last block output peak
}

/// Build 146: what the audio processor is doing right now, from runtime facts
/// rather than the switches alone.
enum PodcastAudioStatus: Equatable, Sendable {
    case disabled, waiting, active, unsupported

    /// `supported` is false for HLS, or when the processor couldn't attach.
    /// `processedRecently` means audio passed through it moments ago.
    init(enabled: Bool, hasEpisode: Bool, supported: Bool, playing: Bool, processedRecently: Bool) {
        if !enabled { self = .disabled }
        else if !hasEpisode { self = .waiting }
        else if !supported { self = .unsupported }
        else { self = playing && processedRecently ? .active : .waiting }
    }
}

/// The DSP chain for one stream. Not thread-safe by design: one audio thread owns it.
final class PodcastAudioProcessor {
    let sampleRate: Double
    let channels: Int
    private(set) var meter = PodcastAudioMeter()

    // Biquad state per channel: [x1, x2, y1, y2] for high-pass then presence.
    private var highPass: [Biquad]
    private var presence: [Biquad]
    private var envelope: Float = 0
    private var limiterGain: Float = 1
    private var loudness: Float = -20      // dB, gated slow average
    private var loudnessPrimed = false
    private var normGain: Float = 0        // dB, smoothed
    private var speechLevel: Float = -30   // dB, recent loud level

    static let threshold: Float = -24
    static let ratio: Float = 3
    static let makeup: Float = 5
    static let ceiling: Float = 0.891      // -1 dBFS
    static let target: Float = -20
    static let gainRange: ClosedRange<Float> = -6...12
    static let gainSlewPerSecond: Float = 1.5
    static let silenceFloor: Float = -45
    static let silenceBelowSpeech: Float = 28

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = max(8_000, sampleRate)
        self.channels = max(1, min(8, channels))
        highPass = (0..<self.channels).map { _ in Biquad.highPass(frequency: 90, q: 0.707, sampleRate: max(8_000, sampleRate)) }
        presence = (0..<self.channels).map { _ in Biquad.peaking(frequency: 2_800, q: 1.0, gainDB: 3, sampleRate: max(8_000, sampleRate)) }
    }

    /// Processes `frames` samples in place on each channel buffer.
    func process(_ buffers: [UnsafeMutablePointer<Float>], frames: Int, parameters: PodcastAudioParameters) {
        guard frames > 0, !buffers.isEmpty else { return }
        let count = min(buffers.count, channels)
        let dt = Float(frames) / Float(sampleRate)

        // 1. Input level for metering and loudness (before processing).
        var sum: Float = 0
        for c in 0..<count {
            let b = buffers[c]
            for i in 0..<frames { let v = b[i]; sum += v * v }
        }
        let rms = sqrt(sum / Float(frames * count))
        let level = rms > 1e-7 ? 20 * log10(rms) : -140
        meter.level = level

        // 2. Silence: absolute floor and relative to recent speech.
        if level > speechLevel { speechLevel += min(level - speechLevel, 6 * dt * 10) }
        else if level > Self.silenceFloor { speechLevel += (level - speechLevel) * min(1, dt / 8) }
        let silent = level < Self.silenceFloor || level < speechLevel - Self.silenceBelowSpeech
        meter.silentFor = parameters.meterSilence && silent ? meter.silentFor + Double(dt) : 0

        // 3. Normalization gain: gated (ignores silence), slow, bounded.
        if parameters.normalize {
            if level > -50 {
                if !loudnessPrimed { loudness = level; loudnessPrimed = true }
                loudness += (level - loudness) * min(1, dt / 3)
            }
            let desired = min(max(Self.target - loudness, Self.gainRange.lowerBound), Self.gainRange.upperBound)
            let step = Self.gainSlewPerSecond * dt
            normGain += max(-step, min(step, desired - normGain))
        } else {
            let step = Self.gainSlewPerSecond * 4 * dt
            normGain += max(-step, min(step, -normGain))
        }
        meter.normalizationGain = normGain

        let processing = parameters.voiceBoost || abs(normGain) > 0.01
        guard processing else {
            meter.peak = peak(buffers, count: count, frames: frames)
            return
        }

        let normLinear = pow(10, normGain / 20)
        let attack = exp(-1 / (0.005 * Float(sampleRate)))
        let release = exp(-1 / (0.120 * Float(sampleRate)))
        let limiterRelease = exp(-1 / (0.050 * Float(sampleRate)))
        let makeupLinear = pow(10, Self.makeup / 20)
        var outPeak: Float = 0

        for i in 0..<frames {
            // Linked stereo detection keeps the image stable.
            var detect: Float = 0
            for c in 0..<count {
                var v = buffers[c][i]
                if parameters.voiceBoost {
                    v = highPass[c].process(v)
                    v = presence[c].process(v)
                }
                v *= normLinear
                buffers[c][i] = v
                detect = max(detect, abs(v))
            }
            var gain: Float = 1
            if parameters.voiceBoost {
                let coefficient = detect > envelope ? attack : release
                envelope = coefficient * envelope + (1 - coefficient) * detect
                let envDB = envelope > 1e-7 ? 20 * log10(envelope) : -140
                let over = envDB - Self.threshold
                let reduction: Float = over > 0 ? over * (1 - 1 / Self.ratio) : 0
                gain = pow(10, -reduction / 20) * makeupLinear
            }
            // Peak limiter on the gained signal.
            var samplePeak: Float = 0
            for c in 0..<count { samplePeak = max(samplePeak, abs(buffers[c][i] * gain)) }
            let needed: Float = samplePeak > Self.ceiling ? Self.ceiling / samplePeak : 1
            limiterGain = needed < limiterGain ? needed : limiterRelease * limiterGain + (1 - limiterRelease) * min(1, needed)
            let total = gain * min(limiterGain, needed)
            for c in 0..<count {
                let out = max(-Self.ceiling, min(Self.ceiling, buffers[c][i] * total))
                buffers[c][i] = out
                outPeak = max(outPeak, abs(out))
            }
        }
        meter.peak = outPeak
    }

    private func peak(_ buffers: [UnsafeMutablePointer<Float>], count: Int, frames: Int) -> Float {
        var value: Float = 0
        for c in 0..<count { for i in 0..<frames { value = max(value, abs(buffers[c][i])) } }
        return value
    }
}

/// A direct-form I biquad.
struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y.isFinite ? y : 0
        return y1
    }

    static func highPass(frequency: Double, q: Double, sampleRate: Double) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate, alpha = sin(w) / (2 * q), cw = cos(w)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 + cw) / 2 / a0), b1: Float(-(1 + cw) / a0), b2: Float((1 + cw) / 2 / a0),
                      a1: Float(-2 * cw / a0), a2: Float((1 - alpha) / a0))
    }

    static func peaking(frequency: Double, q: Double, gainDB: Double, sampleRate: Double) -> Biquad {
        let a = pow(10, gainDB / 40), w = 2 * Double.pi * frequency / sampleRate, alpha = sin(w) / (2 * q), cw = cos(w)
        let a0 = 1 + alpha / a
        return Biquad(b0: Float((1 + alpha * a) / a0), b1: Float(-2 * cw / a0), b2: Float((1 - alpha * a) / a0),
                      a1: Float(-2 * cw / a0), a2: Float((1 - alpha / a) / a0))
    }
}

/// Trim Silence as a rate decision. Never skips audio.
struct PodcastSilenceTrimmer: Equatable, Sendable {
    static let maximumRate = 3.0
    private(set) var boosting = false
    private(set) var savedSeconds = 0.0

    /// The rate to use now. `silentFor` comes from the tap's meter.
    mutating func rate(mode: PodcastTrimSilence, baseSpeed: Double, silentFor: Double) -> Double {
        guard mode != .off else { boosting = false; return baseSpeed }
        boosting = silentFor >= mode.minimumSilence
        return boosting ? min(Self.maximumRate, baseSpeed * mode.factor) : baseSpeed
    }

    /// Listening time saved over `elapsed` seconds of wall time at `rate`.
    mutating func account(elapsed: Double, rate: Double, baseSpeed: Double) {
        guard boosting, elapsed > 0, rate > baseSpeed, baseSpeed > 0 else { return }
        // Media advanced elapsed*rate; at base speed that would have taken elapsed*rate/baseSpeed.
        savedSeconds += elapsed * rate / baseSpeed - elapsed
    }

    mutating func reset() { boosting = false }
}
#endif
