#if os(iOS)
import SwiftUI

// Build 155: Audio Effects. One editor serves the player's EQ button (for
// the station playing, with an optional per-station override) and Radio
// Settings (the settings every station follows). Every control changes the
// real processor; where a source can't be processed, the editor says so.

/// The EQ sheet opened from all three Radio players.
struct KyroRadioEffectsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let player = KyroRadioPlayer.shared
    private let effects = KyroRadioAudioEffects.shared

    var body: some View {
        NavigationStack {
            Form {
                if let station = player.station {
                    Section {
                        HStack(spacing: 12) {
                            KyroRadioArtwork(station: station, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(KyroRadioStationPresentation.title(station)).font(.headline).lineLimit(1)
                                Text(KyroRadioStationPresentation.source(station)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        KyroRadioEffectsStatusRow()
                        Toggle("Custom Settings for This Station", isOn: Binding(
                            get: { effects.hasOverride(station.id) },
                            set: { effects.setOverride($0, stationID: station.id) }))
                    } footer: {
                        Text(effects.hasOverride(station.id)
                             ? "Changes below apply to this station only."
                             : "Changes below apply to every station without its own settings.")
                    }
                    KyroRadioEQEditor(stationID: effects.hasOverride(station.id) ? station.id : nil,
                                      support: player.effectsSupport)
                } else {
                    KyroRadioEQEditor(stationID: nil, support: .none)
                }
            }
            .navigationTitle("Audio Effects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(KyroTheme.accentInk)
        .presentationDetents([.medium, .large])
    }
}

/// Whether effects are running on the station now, refreshed once a second
/// while visible (the processor's own activity, not a guess).
struct KyroRadioEffectsStatusRow: View {
    private let player = KyroRadioPlayer.shared
    private let effects = KyroRadioAudioEffects.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let settings = effects.effective(for: player.station?.id)
            VStack(alignment: .leading, spacing: 6) {
                Label(text(settings), systemImage: symbol(settings))
                    .font(.subheadline)
                    .foregroundStyle(player.effectsRunning ? KyroTheme.accentInk : .secondary)
                if player.iptvLevelingNeedsReconnect {
                    Button("Reconnect to Apply Leveling", systemImage: "arrow.clockwise") { player.reconnectForEffects() }
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private func symbol(_ settings: KyroRadioEQSettings) -> String {
        if player.effectsFailed { return "exclamationmark.triangle" }
        return player.effectsRunning ? "waveform" : "waveform.slash"
    }

    private func text(_ settings: KyroRadioEQSettings) -> String {
        switch player.effectsSupport {
        case .none: return "Nothing is playing."
        case .hlsUnsupported: return "This station streams HLS, which iOS doesn’t let apps process. It plays unchanged."
        case .levelingOnly:
            if !settings.normalize { return "IPTV music: Volume Leveling is available; the equalizer isn’t." }
            if player.iptvLevelingNeedsReconnect { return "Volume Leveling applies when this channel reconnects." }
            return player.effectsRunning ? "Volume Leveling is on for this channel." : "Volume Leveling will start when audio plays."
        case .full:
            if player.effectsFailed { return "Audio effects couldn’t start on this stream. It plays unchanged." }
            if !settings.isActive { return "Effects are off. The stream plays unchanged." }
            return player.effectsRunning ? "Processing audio now: \(settings.summary)." : "Effects start when audio plays."
        }
    }
}

/// The equalizer, presets and leveling for global settings (`stationID`
/// nil) or one station's override.
struct KyroRadioEQEditor: View {
    let stationID: String?
    let support: KyroRadioPlayer.EffectsSupport
    @State private var naming = false
    @State private var presetName = ""
    private let effects = KyroRadioAudioEffects.shared

    private var settings: KyroRadioEQSettings {
        stationID.flatMap { effects.state.stationOverrides[$0] } ?? effects.state.global
    }

    private var eqUnavailable: Bool { support == .levelingOnly || support == .hlsUnsupported }

    var body: some View {
        let current = settings
        Section {
            Toggle("Equalizer", isOn: Binding(get: { current.enabled },
                                              set: { on in effects.edit(stationID: stationID) { $0.enabled = on } }))
            Menu {
                ForEach(KyroRadioEQPreset.allCases.filter { $0 != .custom }) { preset in
                    Button(preset.title) { effects.edit(stationID: stationID) { $0.preset = preset; $0.customName = nil; $0.enabled = true } }
                }
                if !effects.state.savedPresets.isEmpty {
                    Divider()
                    ForEach(effects.state.savedPresets) { saved in
                        Button(saved.name) { effects.apply(saved, stationID: stationID) }
                    }
                }
            } label: {
                LabeledContent("Preset", value: current.presetTitle)
            }
            KyroRadioEQCurve(gains: current.gains, active: current.enabled)
                .frame(height: 72)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            ForEach(0..<KyroRadioEQ.bandCount, id: \.self) { band in
                KyroRadioEQBandRow(band: band, gain: current.gains[band]) { gain in
                    effects.setBand(band, gain: gain, stationID: stationID)
                }
            }
            Button("Reset to Flat", systemImage: "arrow.counterclockwise") { effects.resetToFlat(stationID: stationID) }
                .disabled(current.gains.allSatisfy { $0 == 0 })
            Button("Save as Preset…", systemImage: "square.and.arrow.down") {
                presetName = current.preset == .custom ? (current.customName ?? "") : ""
                naming = true
            }
            .disabled(effects.state.savedPresets.count >= KyroRadioAudioEffectsState.maxSavedPresets
                      && !effects.state.savedPresets.contains { $0.name == current.customName })
        } header: {
            Text("Equalizer")
        } footer: {
            Text(eqUnavailable
                 ? "Saved here, but not applied to the station playing now (see above). It applies to Internet Radio stations with MP3 or AAC streams."
                 : "Ten bands from 32 Hz to 16 kHz. Kyro lowers the input by the largest boost and limits peaks at -0.5 dBFS, so boosts don’t clip.")
        }
        Section {
            Toggle("Volume Leveling", isOn: Binding(get: { current.normalize },
                                                    set: { on in effects.edit(stationID: stationID) { $0.normalize = on } }))
        } footer: {
            Text("Evens out loud and quiet stations. Internet Radio: a slow loudness follower (up to +9 dB, -6 dB). IPTV music: the player’s own compressor, applied when the channel connects.")
        }
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $presetName)
            Button("Save") {
                if effects.savePreset(named: presetName, gains: current.gains) {
                    let name = String(presetName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(KyroRadioAudioEffectsState.maxPresetName))
                    if let saved = effects.state.savedPresets.first(where: { $0.name.lowercased() == name.lowercased() }) {
                        effects.apply(saved, stationID: stationID)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the current band settings. Up to \(KyroRadioAudioEffectsState.maxSavedPresets) presets.")
        }
    }
}

private struct KyroRadioEQBandRow: View {
    let band: Int
    let gain: Float
    let set: (Float) -> Void

    var body: some View {
        let frequency = KyroRadioEQ.frequencies[band]
        HStack(spacing: 10) {
            Text(KyroRadioEQ.label(frequency)).font(.caption.monospacedDigit()).frame(width: 34, alignment: .leading)
            Slider(value: Binding(get: { Double(gain) }, set: { set(Float($0)) }),
                   in: Double(KyroRadioEQ.gainRange.lowerBound)...Double(KyroRadioEQ.gainRange.upperBound),
                   step: Double(KyroRadioEQ.gainStep))
            Text(String(format: "%+.1f", gain)).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(KyroRadioEQ.label(frequency)) hertz band")
        .accessibilityValue(String(format: "%+.1f decibels", gain))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(min(gain + 1, KyroRadioEQ.gainRange.upperBound))
            case .decrement: set(max(gain - 1, KyroRadioEQ.gainRange.lowerBound))
            @unknown default: break
            }
        }
    }
}

/// The processor's actual combined response, drawn from the same filters.
struct KyroRadioEQCurve: View {
    let gains: [Float]
    let active: Bool

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: mid))
            axis.addLine(to: CGPoint(x: size.width, y: mid))
            context.stroke(axis, with: .color(.secondary.opacity(0.4)), lineWidth: 1)
            var curve = Path()
            let steps = 64
            for i in 0...steps {
                let fraction = Double(i) / Double(steps)
                let frequency = 20 * pow(1_000, fraction) // 20 Hz to 20 kHz
                let db = KyroRadioEQProcessor.response(gains: gains, at: frequency)
                let y = mid - CGFloat(max(-15, min(15, db)) / 15) * mid
                let point = CGPoint(x: CGFloat(fraction) * size.width, y: y)
                if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.stroke(curve, with: .color(active ? KyroTheme.accentInk : .secondary), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Settings

/// Radio Settings › Audio Effects.
struct KyroRadioAudioEffectsSettingsPage: View {
    @State private var confirmingReset = false
    private let effects = KyroRadioAudioEffects.shared
    private let library = KyroRadioLibrary.shared

    var body: some View {
        Form {
            Section {
                Text("These settings apply to every station that doesn’t have its own. Effects are off until you turn them on.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            KyroRadioEQEditor(stationID: nil, support: .full)
            if !effects.state.stationOverrides.isEmpty {
                Section {
                    ForEach(effects.state.stationOverrides.keys.sorted(), id: \.self) { id in
                        LabeledContent(stationName(id), value: effects.state.stationOverrides[id]?.summary ?? "")
                            .swipeActions { Button("Remove", role: .destructive) { effects.setOverride(false, stationID: id) } }
                    }
                } header: {
                    Text("Stations with Their Own Settings")
                } footer: {
                    Text("Swipe to remove. The station then follows the settings above.")
                }
            }
            if !effects.state.savedPresets.isEmpty {
                Section("Saved Presets") {
                    ForEach(effects.state.savedPresets) { preset in
                        Text(preset.name)
                            .swipeActions { Button("Delete", role: .destructive) { effects.deletePreset(preset.id) } }
                    }
                }
            }
            Section {
                Button("Reset All Audio Effects", role: .destructive) { confirmingReset = true }
                    .disabled(effects.state == KyroRadioAudioEffectsState())
            } footer: {
                Text("Equalizer and leveling work on Internet Radio MP3 and AAC streams. HLS stations play unchanged. IPTV music channels support Volume Leveling only.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .navigationTitle("Audio Effects")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset all Radio audio effects?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset Audio Effects", role: .destructive) { effects.resetAll() }
        } message: {
            Text("Turns effects off and removes per-station settings and saved presets.")
        }
        .tint(KyroTheme.accentInk)
    }

    private func stationName(_ id: String) -> String {
        if let station = (library.favorites + library.history).first(where: { $0.id == id })?.station {
            return KyroRadioStationPresentation.title(station)
        }
        if let entry = KyroIPTVMusicLibrary.shared.history.first(where: { $0.channelID == id }) {
            return KyroRadioStationPresentation.cleanName(entry.name, collection: entry.collection)
        }
        if KyroRadioPlayer.shared.station?.id == id, let station = KyroRadioPlayer.shared.station {
            return KyroRadioStationPresentation.title(station)
        }
        return "Station"
    }
}

/// Radio Settings › Library Layout.
struct KyroRadioLibraryLayoutSettingsSection: View {
    private let store = KyroRadioLibraryLayoutStore.shared

    var body: some View {
        let layout = store.layout
        Section {
            ForEach(layout.order) { section in
                HStack {
                    Toggle(section.title, isOn: Binding(get: { !layout.hidden.contains(section) },
                                                        set: { on in store.update { if on { $0.hidden.remove(section) } else { $0.hidden.insert(section) } } }))
                    Button { store.update { $0.move(section, by: -1) } } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(layout.order.first == section)
                        .accessibilityLabel("Move \(section.title) Up")
                    Button { store.update { $0.move(section, by: 1) } } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(layout.order.last == section)
                        .accessibilityLabel("Move \(section.title) Down")
                }
            }
            Button("Reset Library Layout") { store.reset() }.disabled(layout == KyroRadioLibraryLayout())
        } header: {
            Text("Library Layout")
        } footer: {
            Text("Library opens first in Radio. Hidden sections stay reachable from search, History and Discover.")
        }
        .kyroSettingsRowSurface()
    }
}
#endif
