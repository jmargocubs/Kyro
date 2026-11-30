#if os(iOS)
import SwiftUI

// Build 143: Radio Now Playing actions shared by Modern Stream, Crimson Noir
// and Classic Walnut: previous and next station, a quick-switch sheet with the
// current list, favorites and recently played, a sleep timer, and station
// information with playback options. None of these touch the audio engines.

/// Previous or next station in the current list. Disabled at either end.
struct KyroRadioStepButton<Label: View>: View {
    let offset: Int
    @ViewBuilder let label: () -> Label
    private let navigator = KyroRadioStationNavigator.shared

    var body: some View {
        let target = navigator.neighbor(offset)
        Button { navigator.step(offset) } label: { label() }
            .disabled(target == nil)
            .opacity(target == nil ? 0.35 : 1)
            .accessibilityLabel(offset < 0 ? "Previous Station" : "Next Station")
            .accessibilityValue(target.map(KyroRadioStationPresentation.title) ?? "None")
    }
}

/// The row of secondary actions under each player's transport.
struct KyroRadioPlayerActionBar: View {
    let tint: Color
    let accent: Color
    /// Off when the theme already shows a favorite button.
    var showsFavorite = true
    @State private var switching = false
    @State private var showingInfo = false
    @State private var showingEffects = false
    private let player = KyroRadioPlayer.shared
    private let effects = KyroRadioAudioEffects.shared
    private let library = KyroRadioLibrary.shared
    private let timer = KyroRadioSleepTimer.shared

    var body: some View {
        HStack(spacing: 0) {
            if showsFavorite, let station = player.station {
                action(library.isFavorite(station.id) ? "heart.fill" : "heart",
                       library.isFavorite(station.id) ? "Favorited" : "Favorite",
                       highlighted: library.isFavorite(station.id)) {
                    library.toggleFavorite(station)
                }
                .accessibilityLabel(library.isFavorite(station.id) ? "Remove from Favorites" : "Add to Favorites")
            }
            action("list.bullet", "Stations") { switching = true }
                .accessibilityLabel("Switch Station")
            Menu {
                KyroRadioSleepMenuItems()
            } label: {
                actionLabel("moon.zzz" + (timer.isActive ? ".fill" : ""), timer.isActive ? "Sleep On" : "Sleep",
                            highlighted: timer.isActive)
            }
            .accessibilityLabel("Sleep Timer")
            .accessibilityValue(timer.deadline.map { "Pauses in \(KyroRadioSleepTimer.remaining(until: $0))" } ?? "Off")
            // Build 155: one compact Audio Effects control in every theme.
            let effectsOn = effects.effective(for: player.station?.id).isActive
            action("slider.vertical.3", "EQ", highlighted: effectsOn) { showingEffects = true }
                .accessibilityLabel("Audio Effects")
                .accessibilityValue(effects.effective(for: player.station?.id).summary)
            action("info.circle", "Info") { showingInfo = true }
                .accessibilityLabel("Station Information and Playback Options")
        }
        .sheet(isPresented: $switching) { NavigationStack { KyroRadioSwitcherSheet() } }
        .sheet(isPresented: $showingInfo) { NavigationStack { KyroRadioStationInfoSheet() } }
        .sheet(isPresented: $showingEffects) { KyroRadioEffectsSheet() }
    }

    private func action(_ symbol: String, _ title: String, highlighted: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { actionLabel(symbol, title, highlighted: highlighted) }
            .buttonStyle(.plain)
    }

    private func actionLabel(_ symbol: String, _ title: String, highlighted: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(highlighted ? accent : tint)
        .frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(Rectangle())
    }
}

struct KyroRadioSleepMenuItems: View {
    private let timer = KyroRadioSleepTimer.shared

    var body: some View {
        if let deadline = timer.deadline {
            Text("Pauses in \(KyroRadioSleepTimer.remaining(until: deadline))")
            Button("Turn Off Sleep Timer", systemImage: "xmark") { timer.cancel() }
        }
        ForEach(KyroRadioSleepTimer.options.filter { $0 > 0 }, id: \.self) { minutes in
            Button(KyroRadioSleepTimer.label(minutes)) { timer.set(minutes: minutes) }
        }
    }
}

/// Switch stations without leaving the player.
struct KyroRadioSwitcherSheet: View {
    enum Source: String, CaseIterable, Identifiable { case list = "This List", favorites = "Favorites", recent = "Recent"; var id: String { rawValue } }
    @Environment(\.dismiss) private var dismiss
    @State private var source: Source = .list
    @State private var iptvFavorites: [KyroRadioStation] = []
    private let navigator = KyroRadioStationNavigator.shared
    private let player = KyroRadioPlayer.shared
    private let library = KyroRadioLibrary.shared
    private let music = KyroIPTVMusicLibrary.shared

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $source) {
                    ForEach(Source.allCases) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            switch source {
            case .list:
                if let context = navigator.activeContext {
                    Section(context.title) { rows(context.stations, context: context) }
                } else {
                    Text("Start a station from a collection, shelf or search to switch within that list.")
                        .foregroundStyle(.secondary)
                }
            case .favorites:
                let stations = library.favorites.map(\.station) + iptvFavorites
                if stations.isEmpty { Text("Stations you favorite appear here.").foregroundStyle(.secondary) }
                rows(stations, context: KyroRadioStationContext(title: "Favorites", stations: stations))
            case .recent:
                let stations = library.history.map(\.station)
                if stations.isEmpty && music.history.isEmpty { Text("Stations you play appear here.").foregroundStyle(.secondary) }
                rows(stations, context: KyroRadioStationContext(title: "Recently Played", stations: stations))
                if !music.history.isEmpty {
                    Section("Recent Music Channels") {
                        ForEach(music.history.prefix(30)) { entry in
                            Button {
                                Task {
                                    if await music.play(channelID: entry.channelID) { dismiss() }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(KyroRadioStationPresentation.cleanName(entry.name, collection: entry.collection))
                                        .foregroundStyle(.primary)
                                    Text(entry.collection.title).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Stations").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { iptvFavorites = await music.favoriteStations() }
    }

    private func title(_ source: Source) -> String {
        source == .list ? (navigator.activeContext?.title ?? "This List") : source.rawValue
    }

    @ViewBuilder
    private func rows(_ stations: [KyroRadioStation], context: KyroRadioStationContext) -> some View {
        ForEach(stations.prefix(KyroRadioStationContext.maxStations)) { station in
            Button {
                navigator.play(station, in: context)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    KyroRadioArtwork(station: station, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(KyroRadioStationPresentation.title(station)).foregroundStyle(.primary).lineLimit(1)
                        Text(KyroRadioStationPresentation.source(station)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if player.station?.id == station.id {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(KyroTheme.accent).accessibilityLabel("Playing")
                    }
                }
            }
        }
    }
}

/// What the station is and the options that apply to it.
struct KyroRadioStationInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let player = KyroRadioPlayer.shared
    private let timer = KyroRadioSleepTimer.shared

    var body: some View {
        List {
            if let station = player.station {
                Section {
                    HStack(spacing: 14) {
                        KyroRadioArtwork(station: station, size: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(KyroRadioStationPresentation.title(station)).font(.headline)
                            Text(KyroRadioStationPresentation.source(station)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if let track = KyroRadioStationPresentation.track(player.track, station: station), player.state == .playing {
                    Section("Now Playing") {
                        LabeledContent("Song", value: track.title)
                        if let artist = track.artist { LabeledContent("Artist", value: artist) }
                        if let album = track.album { LabeledContent("Album", value: album) }
                        LabeledContent("Song details from", value: track.source.title)
                        if track.source == .recognized { Text("Shown now; counted in your history once a second check confirms it.").font(.caption).foregroundStyle(.secondary) }
                        if player.trackArtwork != nil {
                            LabeledContent("Artwork", value: track.source == .providerListing ? "XMPlaylist" : "Apple Music catalogue")
                        }
                    }
                }
                KyroRadioProgrammeSection(station: station).id(station.id)
                Section("Station") {
                    if KyroRadioStationPresentation.title(station) != station.name {
                        LabeledContent("Channel Name", value: station.name)
                    }
                    if let iptv = station.iptv {
                        // Build 156: only a number the provider wrote into the channel name.
                        if let number = KyroRadioChannelNumber.number(for: station) {
                            LabeledContent("Channel Number", value: "\(number)")
                        }
                        LabeledContent("Music Source", value: iptv.collection.title)
                        if !iptv.category.isEmpty { LabeledContent("Category", value: iptv.category) }
                        if !iptv.providerName.isEmpty { LabeledContent("Provider", value: iptv.providerName) }
                    } else {
                        if !station.location.isEmpty { LabeledContent("Location", value: station.location) }
                        if !station.language.isEmpty { LabeledContent("Language", value: station.language.capitalized) }
                        if !station.tags.isEmpty { LabeledContent("Genres", value: station.tags.prefix(5).joined(separator: ", ")) }
                        if let homepage = station.homepage.flatMap(PodcastEpisodeText.safeLink) {
                            Link(destination: homepage) { Label("Station Website", systemImage: "safari") }
                        }
                    }
                    if let format = station.formatLine { LabeledContent("Stream", value: format) }
                    LabeledContent("Type", value: "Live stream")
                }
                KyroRadioNowPlayingCollections(station: station)
                if let position = KyroRadioStationNavigator.shared.positionText {
                    Section("Now Switching Within") { Text(position) }
                }
                Section {
                    Menu {
                        KyroRadioSleepMenuItems()
                    } label: {
                        LabeledContent("Sleep Timer", value: timer.deadline.map { KyroRadioSleepTimer.remaining(until: $0) } ?? "Off")
                    }
                    HStack {
                        Text("Audio Output")
                        Spacer()
                        KyroAudioOutputPicker(tint: .secondary, activeTint: KyroTheme.accent).frame(width: 44, height: 44)
                    }
                    if station.iptv != nil {
                        LabeledContent("Song Identification", value: KyroRadioTrackSettings.shared.preferences.recognizeSongs
                                       ? player.recognitionStatus.message : "Off in Radio Settings")
                    }
                    if station.iptv?.collection == .musicChoice {
                        LabeledContent("Screen Text (Experimental)", value: KyroMusicChoiceOCRSettings.shared.enabled
                                       ? player.musicChoiceStatus.message : "Off in Radio Settings")
                        Button("Capture Next Screen Text Frame", systemImage: "viewfinder") {
                            player.captureMusicChoiceFrame()
                        }
                        .disabled(!KyroMusicChoiceOCRSettings.shared.enabled || player.musicChoiceCaptureStatus == .armed)
                        Text("Saves one frame and its recognized text on this device. Nothing is sent unless you share the file.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let status = player.musicChoiceCaptureStatus.message {
                            Text(status).font(.caption).foregroundStyle(.secondary)
                        }
                        if let url = KyroMusicChoiceFrameDiagnostic.savedURL {
                            ShareLink(item: url) {
                                Label("Share Saved Screen Text Diagnostic", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    if station.iptv != nil {
                        KyroIPTVNowPlayingExtras(station: station, failed: { if case .failed = player.state { true } else { false } }())
                    }
                    Button("Stop Playback", systemImage: "stop.fill", role: .destructive) { player.stop(); dismiss() }
                } header: { Text("Playback") } footer: {
                    Text("Live streams play at the live edge, with no seeking. Previous and Next switch stations; they can’t skip songs. Audio effects are under EQ. A channel number is shown only when your provider labels the channel with one.")
                }
            } else {
                Text("Nothing is playing.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Station Info").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}
#endif
