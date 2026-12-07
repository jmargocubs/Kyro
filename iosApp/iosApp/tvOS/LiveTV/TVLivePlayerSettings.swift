#if os(tvOS)
import AetherEngine
import AVFoundation
import SwiftUI

/// Player settings over the picture (Experimental 6): a compact panel in the style the viewer chose
/// from Infuse. Plain text choices under small headings, a checkmark on the one in use, and most of
/// the picture still visible. Every choice maps to something the player does; the stream section
/// shows only what the engine measured.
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
    @State private var nativeAudio: AVMediaSelectionGroup?
    @State private var nativeSubtitles: AVMediaSelectionGroup?
    @State private var nativeItem: AVPlayerItem?
    @State private var mediaSelectionRevision = 0

    static let panelWidth: CGFloat = 620

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Player Settings").font(.system(size: 30, weight: .bold))
                        Text(channelName).font(.system(size: 22)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                    audio
                    subtitles
                    if LiveTVPlayerControlCapabilities.canChangeAspect(route: route) { picture }
                    playback
                    information
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 54)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: Self.panelWidth)
            .background(Color(white: 0.06).opacity(0.86), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(.vertical, 50)
            .padding(.trailing, TVScreenLayout.overscan.trailing)
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .onExitCommand { dismiss() }
        .onReceive(engine.diagnostics.$liveTelemetry) { telemetry = $0 }
        .task(id: remoteMediaItem.map(ObjectIdentifier.init)) {
            nativeAudio = nil
            nativeSubtitles = nil
            nativeItem = nil
            guard let item = remoteMediaItem else { return }
            let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, remoteMediaItem === item else { return }
            nativeItem = item
            nativeAudio = audio
            nativeSubtitles = subtitles
        }
        .preferredColorScheme(.dark)
    }

    private var remoteMediaItem: AVPlayerItem? {
        route == .remoteHLS ? engine.currentAVPlayerItem : nil
    }

    private var route: LiveTVStatsSample.Route { TVLiveStreamFacts.route(of: engine) }

    // MARK: Sections

    private var audio: some View {
        section("Audio") {
            if route == .remoteHLS {
                if let nativeAudio, nativeAudio.options.count > 1 {
                    nativeTracks(nativeAudio, label: "Audio")
                } else {
                    note("This HLS feed has no alternate audio available.")
                }
            } else if LiveTVPlayerControlCapabilities.canSelectAudio(route: route, trackCount: engine.audioTracks.count) {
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
        section("Subtitles") {
            if route == .remoteHLS, let nativeSubtitles, !nativeSubtitles.options.isEmpty {
                nativeTracks(nativeSubtitles, label: "Subtitles")
            } else if LiveTVPlayerControlCapabilities.canSelectSubtitles(route: route, trackCount: engine.subtitleTracks.count) {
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

    @ViewBuilder
    private func nativeTracks(_ group: AVMediaSelectionGroup, label: String) -> some View {
        if let item = nativeItem, remoteMediaItem === item {
            // AVPlayerItem selection isn't an Aether published track change.
            let _ = mediaSelectionRevision
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            if group.allowsEmptySelection {
                row("Off", isSelected: selected == nil) {
                    guard engine.currentAVPlayerItem === item else { return }
                    item.select(nil, in: group)
                    mediaSelectionRevision &+= 1
                }
            }
            ForEach(group.options.indices, id: \.self) { index in
                let option = group.options[index]
                row(option.displayName.isEmpty ? "\(label) \(index + 1)" : option.displayName,
                    isSelected: selected == option) {
                    guard engine.currentAVPlayerItem === item else { return }
                    item.select(option, in: group)
                    mediaSelectionRevision &+= 1
                }
            }
        }
    }

    private var picture: some View {
        section("Picture") {
            ForEach(TVLivePlaybackOptions.Scaling.allCases) { scaling in
                row(scaling.title, isSelected: options.scaling == scaling) {
                    options.scaling = scaling
                    options.save()
                    engine.videoGravity = scaling.gravity
                }
            }
        }
    }

    private var playback: some View {
        VStack(alignment: .leading, spacing: 34) {
            section("Buffering") {
                ForEach(TVLivePlaybackOptions.Buffering.allCases) { buffering in
                    row(buffering == .fast ? "Fast" : "Steady", isSelected: options.buffering == buffering) {
                        reload { $0.buffering = buffering }
                    }
                }
            }
            section("Decoding") {
                ForEach(TVLivePlaybackOptions.Decoder.allCases) { decoder in
                    row(decoder.title, isSelected: options.decoder == decoder) {
                        reload { $0.decoder = decoder }
                    }
                }
                note(isReplay ? "Buffering and decoding apply to the next program you open."
                     : "Buffering and decoding restart the channel.")
            }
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
        section("Stream") {
            let rows = facts
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows, id: \.0) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        Text(fact.0).foregroundStyle(.white.opacity(0.55))
                        Spacer(minLength: 16)
                        Text(fact.1).multilineTextAlignment(.trailing).monospacedDigit().lineLimit(2)
                    }
                }
                if rows.isEmpty { Text("Nothing measured yet.").foregroundStyle(.white.opacity(0.55)) }
            }
            .font(.system(size: 23))
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .tvReadableRowFocus(cornerRadius: 14)
        }
    }

    /// Measured values only; anything the player has not reported is left out.
    private var facts: [(String, String)] {
        var rows = TVLiveStreamFacts(engine: engine, route: route, telemetry: telemetry).rows
        if let failureDetail { rows.append(("Last error", failureDetail)) }
        return rows
    }

    // MARK: Pieces

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 19, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.5))
                .padding(.leading, 16)
                .padding(.bottom, 4)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 20)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 16).padding(.top, 4)
    }

    private func row(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Text(title).font(.system(size: 26, weight: isSelected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
                if isSelected { Image(systemName: "checkmark").font(.system(size: 22, weight: .bold)) }
            }
        }
        .buttonStyle(TVLiveSettingsRowStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A plain text choice: no surface at rest, a soft white pill with dark text under focus.
struct TVLiveSettingsRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledBody(configuration: configuration) }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .background(isFocused ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .focusEffectDisabled()
                .animation(.easeOut(duration: TVKyroFocus.duration), value: isFocused)
        }
    }
}

extension TVLiveStreamFacts {
    /// What the engine has measured for the playing stream.
    @MainActor static func route(of engine: AetherEngine) -> LiveTVStatsSample.Route {
        switch engine.videoRoute {
        case .none: .none
        case .remoteBypass: .remoteHLS
        case .loopback: .loopbackHLS
        case .software: .software
        case .audio: .audioOnly
        }
    }

    @MainActor init(engine: AetherEngine, route: LiveTVStatsSample.Route, telemetry: LiveTelemetry?) {
        self.init()
        width = Int(engine.sourceVideoWidth)
        height = Int(engine.sourceVideoHeight)
        frameRate = engine.sourceVideoFrameRate
        videoCodec = engine.sourceVideoCodecName
        if let index = engine.activeAudioTrackIndex, let track = engine.audioTracks.first(where: { $0.id == index })
            ?? engine.audioTracks.first {
            audioCodec = track.codec
            audioChannels = track.channels
            isAtmos = track.isAtmos
        }
        self.engine = switch route {
        case .none: nil
        case .remoteHLS: "Apple TV"
        case .loopbackHLS: "Apple TV · Kyro"
        case .software: "Kyro Decoder"
        case .audioOnly: "Audio Only"
        }
        if let telemetry {
            bitrateMbps = telemetry.averageBitrateMbps ?? telemetry.instantBitrateMbps
            bufferSeconds = telemetry.forwardBufferSeconds
            restarts = telemetry.producerRestartCount
            droppedFrames = telemetry.droppedFrameCount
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
