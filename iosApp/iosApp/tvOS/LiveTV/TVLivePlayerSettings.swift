#if os(tvOS)
import AetherEngine
import SwiftUI

/// Player settings over the picture: sound, subtitles, picture, playback and stream details, each in
/// its own section. Every choice maps to something the player does.
struct TVLivePlayerSettings: View {
    let channelName: String
    @ObservedObject var engine: AetherEngine
    let failureDetail: String?
    let isReplay: Bool
    /// Buffering and decoding apply when a stream opens, so the live channel reloads.
    let onReload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options = TVLivePlaybackOptions.load()
    @State private var telemetry: LiveTelemetry?

    var body: some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.35)
            ScrollView {
                VStack(alignment: .leading, spacing: 46) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Player Settings").font(.siloTitle)
                        Text(channelName).font(.siloBody).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                    }
                    audio
                    subtitles
                    if LiveTVPlayerControlCapabilities.canChangeAspect(route: route) { picture }
                    playback
                    information
                }
                .padding(.leading, 64)
                .padding(.trailing, TVScreenLayout.overscan.trailing)
                .padding(.vertical, 70)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 1040)
            .background(Color.siloSurface)
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .onExitCommand { dismiss() }
        .onReceive(engine.diagnostics.$liveTelemetry) { telemetry = $0 }
        .preferredColorScheme(.dark)
    }

    private var route: LiveTVStatsSample.Route {
        switch engine.videoRoute {
        case .none: .none
        case .remoteBypass: .remoteHLS
        case .loopback: .loopbackHLS
        case .software: .software
        case .audio: .audioOnly
        }
    }

    // MARK: Sections

    private var audio: some View {
        section("Audio", symbol: "speaker.wave.2.fill") {
            if LiveTVPlayerControlCapabilities.canSelectAudio(route: route, trackCount: engine.audioTracks.count) {
                ForEach(engine.audioTracks) { track in
                    row(LiveTVTrackLabel.audio(track), isSelected: engine.activeAudioTrackIndex == track.id) {
                        engine.selectAudioTrack(index: track.id)
                    }
                }
            } else {
                note(engine.audioTracks.first.map { "\(LiveTVTrackLabel.audio($0)). This channel has one audio track." }
                     ?? "No audio tracks to choose from.")
            }
        }
    }

    private var subtitles: some View {
        section("Subtitles and CC", symbol: "captions.bubble.fill") {
            if LiveTVPlayerControlCapabilities.canSelectSubtitles(route: route, trackCount: engine.subtitleTracks.count) {
                row("Off", isSelected: engine.activeSubtitleTrackIndex == nil) { engine.clearSubtitle() }
                ForEach(engine.subtitleTracks) { track in
                    row(LiveTVTrackLabel.subtitle(track), isSelected: engine.activeSubtitleTrackIndex == track.id) {
                        engine.selectSubtitleTrack(index: track.id)
                    }
                }
            } else {
                note("This channel isn’t sending subtitles.")
            }
        }
    }

    private var picture: some View {
        section("Picture", symbol: "aspectratio.fill") {
            ForEach(TVLivePlaybackOptions.Scaling.allCases) { scaling in
                row(scaling.title, detail: scaling.detail, isSelected: options.scaling == scaling) {
                    options.scaling = scaling
                    options.save()
                    engine.videoGravity = scaling.gravity
                }
            }
        }
    }

    private var playback: some View {
        section("Playback", symbol: "gauge.with.dots.needle.50percent") {
            ForEach(TVLivePlaybackOptions.Buffering.allCases) { buffering in
                row(buffering.title, detail: buffering.detail, isSelected: options.buffering == buffering) {
                    reload { $0.buffering = buffering }
                }
            }
            Text("Decoding").font(.system(size: 27, weight: .semibold)).padding(.top, 18)
            ForEach(TVLivePlaybackOptions.Decoder.allCases) { decoder in
                row(decoder.title, detail: decoder.detail, isSelected: options.decoder == decoder) {
                    reload { $0.decoder = decoder }
                }
            }
            note(isReplay ? "Playback changes apply to the next program or channel you open."
                 : "Changing these restarts the channel.")
        }
    }

    private func reload(_ change: (inout TVLivePlaybackOptions) -> Void) {
        let before = options
        change(&options)
        guard options != before else { return }
        options.save()
        onReload()
    }

    private var information: some View {
        section("Stream Information", symbol: "waveform.path.ecg") {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(facts, id: \.0) { fact in
                    HStack(alignment: .firstTextBaseline) {
                        Text(fact.0).foregroundStyle(KyroTheme.textSecondary)
                        Spacer(minLength: 30)
                        Text(fact.1).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                }
                if facts.isEmpty { Text("Nothing is playing.").foregroundStyle(KyroTheme.textSecondary) }
            }
            .font(.system(size: 26))
            .padding(28)
            .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .tvReadableRowFocus(cornerRadius: 18)
        }
    }

    /// Measured values only; anything the player has not reported is left out.
    private var facts: [(String, String)] {
        var facts: [(String, String)] = []
        if engine.sourceVideoWidth > 0 {
            let rate = engine.sourceVideoFrameRate.map { String(format: "%.4g fps", $0) }
            facts.append(("Picture", ["\(engine.sourceVideoWidth) × \(engine.sourceVideoHeight)",
                                      engine.sourceVideoCodecName?.uppercased(), rate]
                .compactMap(\.self).joined(separator: " · ")))
        }
        if let decoder = engine.activeAudioDecoder { facts.append(("Sound", decoder)) }
        if let telemetry {
            if let rate = telemetry.averageBitrateMbps ?? telemetry.instantBitrateMbps {
                facts.append(("Bit rate", String(format: "%.1f Mbps", rate)))
            }
            if let buffer = telemetry.forwardBufferSeconds { facts.append(("Buffered", String(format: "%.1f seconds", buffer))) }
            if let dropped = telemetry.droppedFrameCount { facts.append(("Dropped frames", "\(dropped)")) }
            facts.append(("Stream restarts", "\(telemetry.producerRestartCount)"))
        }
        if let failureDetail { facts.append(("Last error", failureDetail)) }
        return facts
    }

    // MARK: Pieces

    private func section(_ title: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(KyroTheme.accentInk) }
                .font(.siloHeadline)
                .padding(.bottom, 6)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary)
    }

    private func row(_ title: String, detail: String? = nil, isSelected: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TVLiveChoiceRow(title: title, detail: detail, isSelected: isSelected)
        }
        .buttonStyle(TVKyroRowStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct TVLiveChoiceRow: View {
    let title: String
    let detail: String?
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 29, weight: .semibold)).lineLimit(2)
                if let detail { Text(detail).font(.system(size: 24)).opacity(0.75).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if isSelected { Image(systemName: "checkmark").font(.system(size: 29, weight: .bold)) }
        }
    }
}

/// A full-width list row: a solid surface that turns white with dark text under focus.
struct TVKyroRowStyle: ButtonStyle {
    var minHeight: CGFloat = 78
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, minHeight: minHeight, isSelected: isSelected)
    }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let minHeight: CGFloat
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
                .background(isFocused ? Color.white : (isSelected ? KyroTheme.selectedFill : Color.siloSurfaceVariant),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .scaleEffect(isFocused && !reduceMotion ? 1.02 : 1)
                .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 16, y: 8)
                .zIndex(isFocused ? 1 : 0)
                .focusEffectDisabled()
                .tvDisabledAppearance()
                .animation(.easeOut(duration: TVKyroFocus.duration), value: isFocused)
        }
    }
}
#endif
