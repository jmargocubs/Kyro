#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation
import Observation
import os

// Build 155: Radio audio effects.
//
// Internet Radio (AVPlayer, progressive MP3/AAC streams): a ten-band
// equalizer, optional volume leveling and a peak limiter, run by
// `KyroRadioEQProcessor` inside an MTAudioProcessingTap on AVFoundation's
// audio thread (KyroRadioAudioTap.swift). HLS stations are not tapped by
// AVFoundation, so they play unprocessed.
//
// IPTV music (AetherEngine, audio only): the engine has no equalizer. Volume
// leveling uses the engine's own compressor and -1 dBFS limiter
// (`AudioShaping`), applied when the channel connects.
//
// Everything is off by default. Effects that are off leave the audio
// untouched, sample for sample.

// MARK: - Bands and presets

enum KyroRadioEQ {
    /// Ten octave bands, ISO centres.
    static let frequencies: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let bandCount = 10
    static let gainRange: ClosedRange<Float> = -12...12
    static let gainStep: Float = 0.5
    static let flat = [Float](repeating: 0, count: bandCount)

    static func label(_ frequency: Double) -> String {
        frequency >= 1_000 ? "\(Int(frequency / 1_000))k" : "\(Int(frequency))"
    }

    /// Exactly `bandCount` finite gains, each in range and on the half-dB step.
    static func clamped(_ gains: [Float]) -> [Float] {
        (0..<bandCount).map { index in
            let value = index < gains.count && gains[index].isFinite ? gains[index] : 0
            let bounded = min(max(value, gainRange.lowerBound), gainRange.upperBound)
            return (bounded / gainStep).rounded() * gainStep
        }
    }
}

enum KyroRadioEQPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case flat, bassBoost, trebleBoost, rock, pop, jazz, classical, vocal, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flat: "Flat"
        case .bassBoost: "Bass Boost"
        case .trebleBoost: "Treble Boost"
        case .rock: "Rock"
        case .pop: "Pop"
        case .jazz: "Jazz"
        case .classical: "Classical"
        case .vocal: "Vocal"
        case .custom: "Custom"
        }
    }

    /// Band gains in dB, 32 Hz to 16 kHz. Custom has its own.
    var gains: [Float]? {
        switch self {
        case .flat: KyroRadioEQ.flat
        case .bassBoost: [6, 5.5, 4.5, 2.5, 1, 0, 0, 0, 0, 0]
        case .trebleBoost: [0, 0, 0, 0, 0, 1, 2.5, 4, 5, 5.5]
        case .rock: [4.5, 3.5, 2, 0, -1, -0.5, 1.5, 3, 4, 4.5]
        case .pop: [-1, 0, 1.5, 3, 3.5, 2.5, 1, 0, -0.5, -1]
        case .jazz: [3, 2, 1, 1.5, -1, -1, 0, 1, 2, 3]
        case .classical: [3.5, 3, 2, 1, 0, 0, 0, 1.5, 2.5, 3]
        case .vocal: [-2, -2, -1, 1, 3, 4, 3.5, 2, 0, -1]
        case .custom: nil
        }
    }
}

/// One complete set of effects: what Radio applies globally, or to one station.
struct KyroRadioEQSettings: Codable, Equatable, Sendable {
    var enabled = false
    var preset: KyroRadioEQPreset = .flat
    var customGains: [Float] = KyroRadioEQ.flat
    /// The saved preset `customGains` came from, for display.
    var customName: String?
    /// Volume leveling: a slow loudness follower on Internet Radio, the
    /// engine's compressor on IPTV music. Independent of the equalizer switch.
    var normalize = false

    static let off = KyroRadioEQSettings()

    var gains: [Float] { KyroRadioEQ.clamped(preset.gains ?? customGains) }
    /// The equalizer changes the sound (on, and not flat).
    var equalizes: Bool { enabled && gains.contains { $0 != 0 } }
    /// Anything at all processes audio.
    var isActive: Bool { equalizes || normalize }

    var presetTitle: String {
        preset == .custom ? (customName ?? KyroRadioEQPreset.custom.title) : preset.title
    }

    var summary: String {
        var parts: [String] = []
        if enabled { parts.append("EQ " + presetTitle) }
        if normalize { parts.append("Leveling") }
        return parts.isEmpty ? "Off" : parts.joined(separator: " · ")
    }

    var normalized: Self {
        var copy = self
        copy.customGains = KyroRadioEQ.clamped(customGains)
        copy.customName = customName.map { String($0.prefix(KyroRadioAudioEffectsState.maxPresetName)) }.flatMap { $0.isEmpty ? nil : $0 }
        if preset != .custom { copy.customName = nil }
        return copy
    }

    /// The processor's parameters.
    var dsp: KyroRadioDSPParameters {
        var values = SIMD16<Float>(repeating: 0)
        for (index, gain) in gains.enumerated() { values[index] = gain }
        return KyroRadioDSPParameters(equalize: equalizes, gains: values, normalize: normalize)
    }
}

struct KyroRadioSavedEQPreset: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var gains: [Float]
}

/// All Radio audio preferences, as stored.
struct KyroRadioAudioEffectsState: Codable, Equatable, Sendable {
    static let key = "kyrox.radio.audioEffects.v1"
    static let maxOverrides = 100
    static let maxSavedPresets = 12
    static let maxPresetName = 24

    var global = KyroRadioEQSettings()
    /// Per-station choices, by station ID. A station without one follows `global`.
    var stationOverrides: [String: KyroRadioEQSettings] = [:]
    var savedPresets: [KyroRadioSavedEQPreset] = []

    func effective(for stationID: String?) -> KyroRadioEQSettings {
        stationID.flatMap { stationOverrides[$0] } ?? global
    }

    var normalized: Self {
        var copy = self
        copy.global = global.normalized
        copy.stationOverrides = Dictionary(uniqueKeysWithValues: stationOverrides
            .filter { !$0.key.isEmpty && $0.key.count <= 200 }
            .sorted { $0.key < $1.key }.prefix(Self.maxOverrides).map { ($0.key, $0.value.normalized) })
        var names = Set<String>()
        copy.savedPresets = savedPresets.compactMap { preset in
            let name = String(preset.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxPresetName))
            guard !name.isEmpty, names.insert(name.lowercased()).inserted else { return nil }
            return KyroRadioSavedEQPreset(id: preset.id, name: name, gains: KyroRadioEQ.clamped(preset.gains))
        }.prefix(Self.maxSavedPresets).map { $0 }
        return copy
    }
}

/// The listener's Radio audio effects. Changing them reaches the playing
/// station at once on Internet Radio; IPTV leveling applies on connect.
@MainActor @Observable
final class KyroRadioAudioEffects {
    static let shared = KyroRadioAudioEffects()

    private(set) var state: KyroRadioAudioEffectsState
    /// Set by the player; called after every change.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = Self.load(from: defaults)
    }

    static func load(from defaults: UserDefaults) -> KyroRadioAudioEffectsState {
        defaults.data(forKey: KyroRadioAudioEffectsState.key)
            .flatMap { try? JSONDecoder().decode(KyroRadioAudioEffectsState.self, from: $0) }?.normalized ?? .init()
    }

    func reload() {
        state = Self.load(from: defaults)
        onChange?()
    }

    func effective(for stationID: String?) -> KyroRadioEQSettings { state.effective(for: stationID) }
    func hasOverride(_ stationID: String) -> Bool { state.stationOverrides[stationID] != nil }

    func update(_ change: (inout KyroRadioAudioEffectsState) -> Void) {
        var next = state
        change(&next)
        next = next.normalized
        guard next != state else { return }
        state = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: KyroRadioAudioEffectsState.key) }
        onChange?()
    }

    /// Edits the settings a station uses: its override when it has one,
    /// otherwise the global settings.
    func edit(stationID: String?, _ change: (inout KyroRadioEQSettings) -> Void) {
        update { state in
            if let stationID, var override = state.stationOverrides[stationID] {
                change(&override)
                state.stationOverrides[stationID] = override
            } else {
                change(&state.global)
            }
        }
    }

    /// Gives a station its own settings, starting from what it uses now.
    func setOverride(_ on: Bool, stationID: String) {
        update { state in
            if on {
                if state.stationOverrides[stationID] == nil { state.stationOverrides[stationID] = state.global }
            } else {
                state.stationOverrides[stationID] = nil
            }
        }
    }

    func resetToFlat(stationID: String?) {
        edit(stationID: stationID) { $0.preset = .flat; $0.customName = nil }
    }

    func setBand(_ index: Int, gain: Float, stationID: String?) {
        edit(stationID: stationID) { settings in
            var gains = settings.gains
            guard gains.indices.contains(index) else { return }
            gains[index] = gain
            settings.customGains = gains
            settings.preset = .custom
            settings.customName = nil
            settings.enabled = true
        }
    }

    @discardableResult
    func savePreset(named raw: String, gains: [Float]) -> Bool {
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(KyroRadioAudioEffectsState.maxPresetName))
        guard !name.isEmpty else { return false }
        var saved = false
        update { state in
            if let index = state.savedPresets.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
                state.savedPresets[index].gains = gains
                saved = true
            } else if state.savedPresets.count < KyroRadioAudioEffectsState.maxSavedPresets {
                state.savedPresets.append(.init(id: UUID(), name: name, gains: gains))
                saved = true
            }
        }
        return saved
    }

    func deletePreset(_ id: UUID) { update { $0.savedPresets.removeAll { $0.id == id } } }

    func apply(_ preset: KyroRadioSavedEQPreset, stationID: String?) {
        edit(stationID: stationID) { settings in
            settings.preset = .custom
            settings.customGains = preset.gains
            settings.customName = preset.name
            settings.enabled = true
        }
    }

    func resetAll() { update { $0 = KyroRadioAudioEffectsState() } }
}

// MARK: - DSP

/// What the audio thread needs: plain values, no references.
struct KyroRadioDSPParameters: Equatable, Sendable {
    var equalize = false
    /// dB for bands 0..<10; the rest unused.
    var gains = SIMD16<Float>(repeating: 0)
    var normalize = false

    var isActive: Bool { equalize || normalize }
}

/// The equalizer, leveler and limiter. Not thread-safe: one instance per
/// audio stream, called from one thread. No allocation in `process`.
///
/// - Equalizer: RBJ biquads, a low shelf at 32 Hz, peaking filters (Q 1.41)
///   from 64 Hz to 8 kHz and a high shelf at 16 kHz. A band above 45% of the
///   sample rate is skipped.
/// - Headroom: the input is lowered by the largest band boost first, so the
///   boost itself doesn't clip.
/// - Leveling: one gain for all channels from a slow loudness follower
///   (target -16 dBFS RMS, +9/-6 dB at most, held during near-silence).
/// - Limiter: linked across channels, instant attack, 80 ms release, ceiling
///   -0.5 dBFS. Runs only while some effect is active.
final class KyroRadioEQProcessor {
    static let ceiling: Float = 0.944
    static let normalizeTarget: Float = -16
    static let normalizeMaxBoost: Float = 9
    static let normalizeMaxCut: Float = -6
    static let silenceFloor: Float = -50

    let sampleRate: Double
    let channels: Int
    private var applied = KyroRadioDSPParameters()
    private var active = false
    /// b0 b1 b2 a1 a2 per band.
    private var coefficients = [Float](repeating: 0, count: KyroRadioEQ.bandCount * 5)
    private var bandEnabled = [Bool](repeating: false, count: KyroRadioEQ.bandCount)
    /// z1 z2 per band per channel.
    private var state: [Float]
    private var preamp: Float = 1
    private var levelDB: Float = -20
    private(set) var normalizeGainDB: Float = 0
    private var limiterGain: Float = 1
    private let releaseCoefficient: Float
    private let followerAttack: Float
    private let followerRelease: Float
    /// The smallest limiter gain in the last block (1 = no limiting).
    private(set) var lastLimiterGain: Float = 1

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, min(channels, 8))
        state = [Float](repeating: 0, count: KyroRadioEQ.bandCount * 2 * max(1, min(channels, 8)))
        releaseCoefficient = Float(exp(-1 / (0.080 * sampleRate)))
        // Per-block follower constants are derived per block from its length.
        followerAttack = 0.6
        followerRelease = 3.0
    }

    func process(_ buffers: [UnsafeMutablePointer<Float>], frames: Int, parameters: KyroRadioDSPParameters) {
        guard parameters.isActive else {
            if active { reset() }
            return
        }
        if !active || parameters != applied { configure(parameters) }
        active = true
        let count = min(buffers.count, channels)
        guard frames > 0, count > 0 else { return }

        if parameters.equalize {
            for c in 0..<count {
                let x = buffers[c]
                if preamp != 1 { for i in 0..<frames { x[i] *= preamp } }
                for band in 0..<KyroRadioEQ.bandCount where bandEnabled[band] {
                    let k = band * 5
                    let b0 = coefficients[k], b1 = coefficients[k + 1], b2 = coefficients[k + 2]
                    let a1 = coefficients[k + 3], a2 = coefficients[k + 4]
                    let s = (c * KyroRadioEQ.bandCount + band) * 2
                    var z1 = state[s], z2 = state[s + 1]
                    for i in 0..<frames {
                        let input = x[i]
                        let output = b0 * input + z1
                        z1 = b1 * input - a1 * output + z2
                        z2 = b2 * input - a2 * output
                        x[i] = output
                    }
                    // Flush denormals.
                    state[s] = abs(z1) < 1e-20 ? 0 : z1
                    state[s + 1] = abs(z2) < 1e-20 ? 0 : z2
                }
            }
        }

        var startGain: Float = 1, endGain: Float = 1
        if parameters.normalize {
            var sum: Float = 0
            for c in 0..<count { let x = buffers[c]; for i in 0..<frames { sum += x[i] * x[i] } }
            let rms = sqrt(sum / Float(frames * count))
            let blockDB = 20 * log10(max(rms, 1e-9))
            let seconds = Float(Double(frames) / sampleRate)
            if blockDB > Self.silenceFloor {
                let tau = blockDB > levelDB ? followerAttack : followerRelease
                levelDB += (blockDB - levelDB) * (1 - exp(-seconds / tau))
            }
            let previous = normalizeGainDB
            normalizeGainDB = min(max(Self.normalizeTarget - levelDB, Self.normalizeMaxCut), Self.normalizeMaxBoost)
            startGain = pow(10, previous / 20)
            endGain = pow(10, normalizeGainDB / 20)
        }

        // Leveling ramp and limiter, linked across channels.
        var minimum: Float = 1
        let step = (endGain - startGain) / Float(frames)
        for i in 0..<frames {
            let gain = startGain + step * Float(i)
            var peak: Float = 0
            for c in 0..<count { peak = max(peak, abs(buffers[c][i] * gain)) }
            limiterGain = 1 - (1 - limiterGain) * releaseCoefficient
            if peak * limiterGain > Self.ceiling { limiterGain = Self.ceiling / peak }
            minimum = min(minimum, limiterGain)
            let total = gain * limiterGain
            for c in 0..<count { buffers[c][i] *= total }
        }
        lastLimiterGain = minimum
    }

    private func configure(_ parameters: KyroRadioDSPParameters) {
        let wasEqualizing = applied.equalize && active
        applied = parameters
        var maxBoost: Float = 0
        for band in 0..<KyroRadioEQ.bandCount {
            let gain = parameters.gains[band]
            let frequency = KyroRadioEQ.frequencies[band]
            bandEnabled[band] = gain != 0 && frequency < 0.45 * sampleRate
            guard bandEnabled[band] else { continue }
            maxBoost = max(maxBoost, gain)
            let kind: Kind = band == 0 ? .lowShelf : band == KyroRadioEQ.bandCount - 1 ? .highShelf : .peaking
            let c = Self.biquad(kind, frequency: frequency, gainDB: Double(gain), q: 1.41, sampleRate: sampleRate)
            for j in 0..<5 { coefficients[band * 5 + j] = c[j] }
        }
        preamp = pow(10, -maxBoost / 20)
        if !wasEqualizing { for i in state.indices { state[i] = 0 } }
    }

    private func reset() {
        active = false
        for i in state.indices { state[i] = 0 }
        limiterGain = 1
        lastLimiterGain = 1
        normalizeGainDB = 0
        levelDB = -20
    }

    enum Kind { case lowShelf, peaking, highShelf }

    /// Robert Bristow-Johnson's cookbook, normalized by a0: [b0, b1, b2, a1, a2].
    static func biquad(_ kind: Kind, frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> [Float] {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosw = cos(w0), sinw = sin(w0)
        let alpha = sinw / (2 * q)
        var b0, b1, b2, a0, a1, a2: Double
        switch kind {
        case .peaking:
            b0 = 1 + alpha * a; b1 = -2 * cosw; b2 = 1 - alpha * a
            a0 = 1 + alpha / a; a1 = -2 * cosw; a2 = 1 - alpha / a
        case .lowShelf:
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) - (a - 1) * cosw + s)
            b1 = 2 * a * ((a - 1) - (a + 1) * cosw)
            b2 = a * ((a + 1) - (a - 1) * cosw - s)
            a0 = (a + 1) + (a - 1) * cosw + s
            a1 = -2 * ((a - 1) + (a + 1) * cosw)
            a2 = (a + 1) + (a - 1) * cosw - s
        case .highShelf:
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) + (a - 1) * cosw + s)
            b1 = -2 * a * ((a - 1) + (a + 1) * cosw)
            b2 = a * ((a + 1) + (a - 1) * cosw - s)
            a0 = (a + 1) - (a - 1) * cosw + s
            a1 = 2 * ((a - 1) - (a + 1) * cosw)
            a2 = (a + 1) - (a - 1) * cosw - s
        }
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0].map { Float($0) }
    }

    /// The equalizer's magnitude response at `frequency`, in dB (settings
    /// curve and checks).
    static func response(gains: [Float], at frequency: Double, sampleRate: Double = 48_000) -> Double {
        var total = 0.0
        let w = 2 * Double.pi * frequency / sampleRate
        for (band, gain) in KyroRadioEQ.clamped(gains).enumerated() where gain != 0 && KyroRadioEQ.frequencies[band] < 0.45 * sampleRate {
            let kind: Kind = band == 0 ? .lowShelf : band == KyroRadioEQ.bandCount - 1 ? .highShelf : .peaking
            let c = biquad(kind, frequency: KyroRadioEQ.frequencies[band], gainDB: Double(gain), q: 1.41, sampleRate: sampleRate).map(Double.init)
            let (cos1, sin1, cos2, sin2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
            let numRe = c[0] + c[1] * cos1 + c[2] * cos2, numIm = -(c[1] * sin1 + c[2] * sin2)
            let denRe = 1 + c[3] * cos1 + c[4] * cos2, denIm = -(c[3] * sin1 + c[4] * sin2)
            total += 10 * log10((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm))
        }
        return total
    }
}

/// Shared between the main thread (parameters) and the audio thread. The
/// audio thread only ever try-locks, so it never waits; on contention it
/// keeps the parameters it last read.
final class KyroRadioDSPControl: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var pending = KyroRadioDSPParameters()
    private var audioCopy = KyroRadioDSPParameters()
    /// Uptime (ns) of the last block that ran through active effects.
    private(set) var lastProcessed: UInt64 = 0
    private(set) var lastLimiterGain: Float = 1
    private(set) var normalizeGainDB: Float = 0

    init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    var parameters: KyroRadioDSPParameters {
        get { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return pending }
        set { os_unfair_lock_lock(lock); pending = newValue; os_unfair_lock_unlock(lock) }
    }

    /// Audio thread.
    func parametersForAudio() -> KyroRadioDSPParameters {
        if os_unfair_lock_trylock(lock) {
            audioCopy = pending
            os_unfair_lock_unlock(lock)
        }
        return audioCopy
    }

    /// Audio thread.
    func didProcess(_ processor: KyroRadioEQProcessor, active: Bool) {
        lastLimiterGain = processor.lastLimiterGain
        normalizeGainDB = processor.normalizeGainDB
        if active { lastProcessed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    }

    func processed(within seconds: Double) -> Bool {
        let last = lastProcessed, now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return last > 0 && Double(now &- min(last, now)) <= seconds * 1_000_000_000
    }
}

// MARK: - Settings Backup

/// `radio.audioEffects` and `radio.stationEffects`. Gains travel as half-dB
/// steps encoded one character each, so a full curve fits a backup string.
enum KyroRadioEffectsBackup {
    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLM") // 49 steps: -12…+12 dB

    static func encodeGains(_ gains: [Float]) -> String {
        String(KyroRadioEQ.clamped(gains).map { alphabet[Int((($0 + 12) * 2).rounded())] })
    }

    static func decodeGains(_ text: String) -> [Float]? {
        guard text.count == KyroRadioEQ.bandCount else { return nil }
        let values = text.map { character in alphabet.firstIndex(of: character).map { Float($0) / 2 - 12 } }
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        return values.compactMap { $0 }
    }

    /// A preset name a backup can carry: printable, no separators, links or paths.
    static func portableName(_ name: String) -> String {
        var text = name.unicodeScalars.filter { $0.value >= 0x20 && $0 != "|" && $0 != "/" }.map(String.init).joined()
        while text.contains("..") { text = text.replacingOccurrences(of: "..", with: ".") }
        text = text.replacingOccurrences(of: ":", with: " ")
        return String(text.trimmingCharacters(in: .whitespaces).prefix(KyroRadioAudioEffectsState.maxPresetName))
    }

    /// Global settings plus saved presets.
    static func encode(_ state: KyroRadioAudioEffectsState) -> BackupValue {
        let global = state.global
        let presets = state.savedPresets.compactMap { preset -> BackupValue? in
            let name = portableName(preset.name)
            guard !name.isEmpty else { return nil }
            return .string(name + "|" + encodeGains(preset.gains))
        }
        return .record([
            "enabled": .bool(global.enabled), "preset": .string(global.preset.rawValue),
            "gains": .string(encodeGains(global.customGains)), "normalize": .bool(global.normalize),
            "presetName": .string(portableName(global.customName ?? "")),
            "saved": .array(presets),
        ])
    }

    static func decode(_ value: BackupValue) -> (global: KyroRadioEQSettings, presets: [KyroRadioSavedEQPreset])? {
        guard case .record(let fields) = value,
              Set(fields.keys) == ["enabled", "preset", "gains", "normalize", "presetName", "saved"],
              case .bool(let enabled) = fields["enabled"], case .string(let presetRaw) = fields["preset"],
              let preset = KyroRadioEQPreset(rawValue: presetRaw), case .string(let gainText) = fields["gains"],
              let gains = decodeGains(gainText), case .bool(let normalize) = fields["normalize"],
              case .string(let presetName) = fields["presetName"], presetName.count <= KyroRadioAudioEffectsState.maxPresetName,
              case .array(let saved) = fields["saved"], saved.count <= KyroRadioAudioEffectsState.maxSavedPresets else { return nil }
        var presets: [KyroRadioSavedEQPreset] = []
        for member in saved {
            guard case .string(let text) = member else { return nil }
            let parts = text.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, parts[0].count <= KyroRadioAudioEffectsState.maxPresetName,
                  let values = decodeGains(String(parts[1])) else { return nil }
            presets.append(.init(id: UUID(), name: String(parts[0]), gains: values))
        }
        let global = KyroRadioEQSettings(enabled: enabled, preset: preset, customGains: gains,
                                         customName: presetName.isEmpty ? nil : presetName, normalize: normalize).normalized
        return (global, presets)
    }

    /// Per-station overrides for Radio Browser stations (portable station
    /// UUIDs) as "uuid|e|n|preset|gains". IPTV channel choices are
    /// provider-scoped and stay on the device.
    static func encodeStations(_ overrides: [String: KyroRadioEQSettings]) -> BackupValue {
        let rows = overrides.sorted { $0.key < $1.key }.compactMap { id, settings -> BackupValue? in
            guard let uuid = UUID(uuidString: id) else { return nil }
            let index = KyroRadioEQPreset.allCases.firstIndex(of: settings.preset) ?? 0
            return .string("\(uuid.uuidString.lowercased())|\(settings.enabled ? 1 : 0)|\(settings.normalize ? 1 : 0)|\(index)|\(encodeGains(settings.customGains))")
        }
        return .array(Array(rows.prefix(SettingsBackupSafety.maxArrayMembers)))
    }

    static func decodeStations(_ value: BackupValue) -> [String: KyroRadioEQSettings]? {
        guard case .array(let rows) = value, rows.count <= SettingsBackupSafety.maxArrayMembers else { return nil }
        var result: [String: KyroRadioEQSettings] = [:]
        for row in rows {
            guard case .string(let text) = row else { return nil }
            let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 5, let uuid = UUID(uuidString: parts[0]), ["0", "1"].contains(parts[1]), ["0", "1"].contains(parts[2]),
                  let index = Int(parts[3]), KyroRadioEQPreset.allCases.indices.contains(index),
                  let gains = decodeGains(parts[4]) else { return nil }
            result[uuid.uuidString.lowercased()] = KyroRadioEQSettings(
                enabled: parts[1] == "1", preset: KyroRadioEQPreset.allCases[index], customGains: gains,
                customName: nil, normalize: parts[2] == "1")
        }
        return result
    }
}
#endif
