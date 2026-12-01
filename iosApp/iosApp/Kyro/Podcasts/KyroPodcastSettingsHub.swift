#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

// Build 145: one Podcast Settings destination. Every podcast preference lives
// here; the player, Up Next and show pages keep only contextual shortcuts
// that open the same screens.

struct KyroPodcastSettings: View {
    enum Destination: String, CaseIterable, Identifiable, Hashable {
        case playback, skipping, autoplay, subscriptions, downloads, appearance, notifications, shows, statistics, importExport
        var id: String { rawValue }

        var title: String {
            switch self {
            case .playback: "Playback & Audio"
            case .skipping: "Ad & Intro Skipping"
            case .autoplay: "Autoplay & Queue"
            case .subscriptions: "Subscriptions & Updates"
            case .downloads: "Downloads & Storage"
            case .appearance: "Appearance & Discover"
            case .notifications: "Notifications"
            case .shows: "Per-Show Preferences"
            case .statistics: "Listening Statistics"
            case .importExport: "Import & Export"
            }
        }

        var symbol: String {
            switch self {
            case .playback: "waveform"
            case .skipping: "forward.end.alt"
            case .autoplay: "play.circle"
            case .subscriptions: "arrow.clockwise"
            case .downloads: "arrow.down.circle"
            case .appearance: "paintpalette"
            case .notifications: "bell.badge"
            case .shows: "square.grid.2x2"
            case .statistics: "chart.bar.xaxis"
            case .importExport: "square.and.arrow.up.on.square"
            }
        }
    }

    /// A subsection to open directly (contextual links).
    var initial: Destination?
    @State private var opened: Destination?
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        Form {
            Section {
                ForEach(Destination.allCases) { destination in
                    // Build 153: a view destination, not a path value. Settings
                    // runs inside the router's shared NavigationPath; values
                    // pushed there outlived the page that pushed them, so Back
                    // skipped pages or revealed a stale one.
                    NavigationLink {
                        KyroPodcastSettingsPage(destination: destination)
                    } label: {
                        LabeledContent {
                            Text(summary(destination)).foregroundStyle(.secondary).lineLimit(1)
                        } label: {
                            Label(destination.title, systemImage: destination.symbol)
                        }
                    }
                }
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Podcast Settings").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { KyroPodcastSettingsPage(destination: $0) }
        .onAppear { if let initial, opened == nil { opened = initial } }
    }

    private func summary(_ destination: Destination) -> String {
        switch destination {
        case .playback: return "\(library.preferences.speed.formatted())× · " + PodcastAudioPreset.matching(automation.audio.profile).title
        case .skipping: return automation.audio.skipSegments ? "On" : "Off"
        case .autoplay: return automation.isAutoplayOn ? automation.autoplay.mode.title : "Off"
        case .subscriptions: return "\(library.shows.count)"
        case .downloads: return automation.automation.autoDownload ? "Automatic" : "Manual"
        case .appearance: return library.preferences.theme.title
        case .notifications: return automation.automation.notifications ? "On" : "Off"
        case .shows: return "\(automation.showPreferences.count) customized"
        case .statistics: return "On-device activity"
        case .importExport: return "RSS, OPML"
        }
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(max(1, minutes)) min"
    }

    static func sleepLabel(_ minutes: Int) -> String {
        switch minutes {
        case -1: "End of Episode"
        case 0: "Off"
        default: "\(minutes) minutes"
        }
    }
}

struct KyroPodcastSettingsPage: View {
    let destination: KyroPodcastSettings.Destination

    var body: some View {
        Group {
            switch destination {
            case .autoplay: KyroPodcastAutoplaySettingsView()
            case .shows: KyroPodcastShowPreferencesList()
            default:
                Form { content }
                    .scrollContentBackground(.hidden)
                    .background(SettingsBackdrop())
                    .tint(KyroTheme.accentInk)
                    .navigationTitle(destination.title).navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch destination {
        case .playback: KyroPodcastPlaybackSettingsSections()
        case .skipping: KyroPodcastSkippingSettingsSections()
        case .subscriptions: KyroPodcastSubscriptionSettingsSections()
        case .downloads: KyroPodcastDownloadSettingsSections()
        case .appearance: KyroPodcastAppearanceSettingsSections()
        case .notifications:
            // Build 151: the same sections as Settings › Notifications › Podcasts.
            KyroNotificationAreaSections(area: .podcasts)
            Section {
                NavigationLink { KyroNotificationSettings() } label: {
                    Label("All Notification Settings", systemImage: "bell.badge")
                }
            } footer: {
                Text("Quiet hours, previews and the master switch apply to podcast alerts too.")
            }
            .kyroSettingsRowSurface()
        case .statistics: KyroPodcastStatisticsSettingsSection()
        case .importExport: KyroPodcastImportExportSections()
        case .autoplay, .shows: EmptyView()
        }
    }
}

// MARK: - Playback & Audio

@MainActor
private func podcastPreference<T: Sendable>(_ key: WritableKeyPath<PodcastPreferences, T> & Sendable) -> Binding<T> {
    Binding(get: { MainActor.assumeIsolated { KyroPodcastLibrary.shared.preferences[keyPath: key] } }, set: { value in
        MainActor.assumeIsolated {
            var preferences = KyroPodcastLibrary.shared.preferences
            preferences[keyPath: key] = value
            KyroPodcastPlayer.shared.updatePreferences(preferences)
        }
    })
}

@MainActor
private func audioBinding<T: Sendable>(_ key: WritableKeyPath<PodcastAudioSettings, T> & Sendable) -> Binding<T> {
    Binding(get: { MainActor.assumeIsolated { KyroPodcastAutomation.shared.audio[keyPath: key] } }, set: { value in
        MainActor.assumeIsolated {
            KyroPodcastAutomation.shared.updateAudio { $0[keyPath: key] = value }
            KyroPodcastPlayer.shared.applyAudioSettings()
        }
    })
}

struct KyroPodcastPlaybackSettingsSections: View {
    private let automation = KyroPodcastAutomation.shared

    var body: some View {
        Section {
            Picker("Playback Speed", selection: podcastPreference(\.speed)) {
                ForEach(PodcastPreferences.speeds, id: \.self) { Text($0.formatted() + "×").tag($0) }
            }
            Picker("Skip Back", selection: podcastPreference(\.back)) {
                ForEach(PodcastPreferences.skips, id: \.self) { Text("\($0) seconds").tag($0) }
            }
            Picker("Skip Forward", selection: podcastPreference(\.forward)) {
                ForEach(PodcastPreferences.skips, id: \.self) { Text("\($0) seconds").tag($0) }
            }
            Picker("Default Sleep Timer", selection: podcastPreference(\.sleepMinutes)) {
                ForEach(PodcastPreferences.sleepOptions, id: \.self) { Text(KyroPodcastSettings.sleepLabel($0)).tag($0) }
            }
        } header: { Text("Playback") } footer: {
            Text("Speed keeps the natural pitch of voices. Shows can use their own speed and skip intervals.")
        }
        .kyroSettingsRowSurface()
        KyroPodcastAudioEffectsSections(showID: nil)
        KyroPodcastAudioStatusSection()
    }
}

/// Preset, Trim Silence, Voice Boost and Volume Normalization, for all shows
/// (`showID` nil) or one show (inheriting the global value when unset).
struct KyroPodcastAudioEffectsSections: View {
    let showID: String?
    private let automation = KyroPodcastAutomation.shared

    var body: some View {
        let profile = automation.audioProfile(for: showID)
        Section {
            Picker("Preset", selection: Binding(get: { PodcastAudioPreset.matching(profile) }, set: { preset in
                guard preset != .custom else { return }
                if let showID {
                    let target: PodcastAudioProfile = preset == .enhancedVoice ? .enhancedVoice : .standard
                    automation.updateShow(showID) {
                        $0.trimSilence = target.trimSilence; $0.voiceBoost = target.voiceBoost; $0.normalize = target.normalize
                    }
                } else {
                    automation.updateAudio { $0.apply(preset) }
                }
                KyroPodcastPlayer.shared.applyAudioSettings()
            })) {
                ForEach(PodcastAudioPreset.allCases) { Text($0.title).tag($0) }
            }
            Picker("Trim Silence", selection: Binding(get: { profile.trimSilence }, set: { value in
                if let showID { automation.updateShow(showID) { $0.trimSilence = value } } else { automation.updateAudio { $0.trimSilence = value } }
                KyroPodcastPlayer.shared.applyAudioSettings()
            })) {
                ForEach(PodcastTrimSilence.allCases) { Text($0.title).tag($0) }
            }
            .disabled(PodcastTrimSilence.isSuspended)
            if PodcastTrimSilence.isSuspended {
                // Build 161: see PodcastTrimSilence.isSuspended.
                Text("Trim Silence is paused in this build. Speeding through pauses caused brief audio dropouts at the first word after each pause. Your choice is kept.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Voice Boost", isOn: Binding(get: { profile.voiceBoost }, set: { value in
                if let showID { automation.updateShow(showID) { $0.voiceBoost = value } } else { automation.updateAudio { $0.voiceBoost = value } }
                KyroPodcastPlayer.shared.applyAudioSettings()
            }))
            Toggle("Volume Normalization", isOn: Binding(get: { profile.normalize }, set: { value in
                if let showID { automation.updateShow(showID) { $0.normalize = value } } else { automation.updateAudio { $0.normalize = value } }
                KyroPodcastPlayer.shared.applyAudioSettings()
            }))
            if let showID, automation.preferences(for: showID).audio.trimSilence != nil
                || automation.preferences(for: showID).voiceBoost != nil || automation.preferences(for: showID).normalize != nil {
                Button("Use Global Audio Settings") {
                    automation.updateShow(showID) { $0.trimSilence = nil; $0.voiceBoost = nil; $0.normalize = nil }
                    KyroPodcastPlayer.shared.applyAudioSettings()
                }
            }
        } header: { Text(showID == nil ? "Audio Effects" : "Audio Effects for This Show") } footer: {
            Text("Enhanced Voice turns on Voice Boost, Volume Normalization and gentle Trim Silence. Trim Silence never removes audio: it briefly speeds through long pauses and returns to your speed when speech resumes. Works with downloaded episodes and standard MP3, AAC and M4A streams; HLS (.m3u8) streams play unprocessed.")
        }
        .kyroSettingsRowSurface()
        if showID == nil {
            Section {
                NavigationLink("Listening Time Saved") { KyroPodcastLibraryPage(shelf: .statistics) }
            }
            .kyroSettingsRowSurface()
        }
    }
}

// MARK: - Ad & Intro Skipping

struct KyroPodcastSkippingSettingsSections: View {
    private let automation = KyroPodcastAutomation.shared
    private let segments = KyroPodcastSegmentStore.shared

    var body: some View {
        Section {
            Toggle("Skip Ads and Sponsors", isOn: audioBinding(\.skipSegments))
            ForEach(PodcastSegmentKind.allCases) { kind in
                Toggle(kind.title, isOn: Binding(get: { automation.audio.segmentKinds.contains(kind) }, set: { on in
                    automation.updateAudio { if on { $0.segmentKinds.insert(kind) } else { $0.segmentKinds.remove(kind) } }
                }))
                .disabled(!automation.audio.skipSegments)
            }
        } header: { Text("Segments") } footer: {
            Text("Off by default. Kyro skips only segments with exact start and end times: chapters in the audio file named as ads, sponsors or promotions, the feed's chapter list when it matches the episode's length, and segments you mark that match the playing audio. After each skip, Undo plays the segment and it is not skipped again.")
        }
        .kyroSettingsRowSurface()
        Section {
            Picker("Skip Intro", selection: audioBinding(\.introSkip)) {
                ForEach(PodcastAudioSettings.lengthOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) }
            }
            Picker("Skip Outro", selection: audioBinding(\.outroSkip)) {
                ForEach(PodcastAudioSettings.lengthOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) }
            }
        } header: { Text("Intro and Outro Defaults") } footer: {
            Text("Usually set per show in Per-Show Preferences. The intro is skipped only when an episode starts from the beginning, never when you resume. The outro ends the episode early and continues with Up Next or autoplay.")
        }
        .kyroSettingsRowSurface()
        Section {
            LabeledContent("Marked Segments", value: "\(segments.marked.values.reduce(0) { $0 + $1.count })")
            NavigationLink("Per-Show Overrides") { KyroPodcastShowPreferencesList() }
        } header: { Text("Your Marks") } footer: {
            Text("Mark an ad from the player’s Audio Effects. Marks skip automatically only on the same downloaded file or during the playback you made them in; otherwise Kyro asks first. Automatic transcript- or AI-based detection isn't offered: it can't run reliably on this iPhone without cloud services.")
        }
        .kyroSettingsRowSurface()
    }
}

// MARK: - Subscriptions & Updates

struct KyroPodcastSubscriptionSettingsSections: View {
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared
    private let refresher = KyroPodcastRefreshCoordinator.shared

    var body: some View {
        Section {
            Picker("Refresh Feeds", selection: podcastPreference(\.refreshHours)) {
                ForEach(PodcastPreferences.refreshIntervals, id: \.self) { Text($0 == 0 ? "Manually" : "Every \($0) hours").tag($0) }
            }
            Toggle("Background Refresh", isOn: Binding(get: { automation.automation.backgroundRefresh },
                                                       set: { value in automation.updateAutomation { $0.backgroundRefresh = value } }))
            KyroPodcastRefreshStatusLine()
            Button(refresher.isRunning ? "Refreshing…" : "Refresh All Now") { Task { await refresher.refresh(.manual) } }
                .disabled(refresher.isRunning)
        } header: { Text("Updates") } footer: {
            Text("Feeds older than the interval refresh when you open Podcasts. iOS decides when, or whether, background refresh runs.")
        }
        .kyroSettingsRowSurface()
        Section("Subscriptions") {
            if library.shows.isEmpty { Text("No subscriptions yet.").foregroundStyle(.secondary) }
            ForEach(library.shows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { show in
                NavigationLink { KyroPodcastShowSettingsView(show: show) } label: {
                    HStack(spacing: 10) {
                        KyroPodcastArtwork(url: show.artwork, size: 36)
                        Text(show.title).lineLimit(1)
                    }
                }
                .swipeActions {
                    Button("Unsubscribe", role: .destructive) {
                        library.unsubscribe(show)
                        KyroPodcastPlaylists.shared.reconcile(subscribed: library.shows.map(\.id))
                    }
                }
            }
        }
        .kyroSettingsRowSurface()
        // Build 161: listening status across every subscription.
        Section {
            KyroPodcastCatchUpAllRow()
        } header: {
            Text("Listening Status")
        } footer: {
            Text("New shows ask where to start when you follow them. Marks you make never add listening time or history.")
        }
        .kyroSettingsRowSurface()
    }
}

// MARK: - Downloads & Storage

struct KyroPodcastDownloadSettingsSections: View {
    private let automation = KyroPodcastAutomation.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        let settings = automation.automation
        Section {
            Toggle("Wi-Fi Only", isOn: podcastPreference(\.wifiOnly))
            Toggle("Remove Downloads After Playing", isOn: podcastPreference(\.removeCompleted))
        } header: { Text("Downloads") }
        .kyroSettingsRowSurface()
        Section {
            Toggle("Download New Episodes", isOn: Binding(get: { settings.autoDownload },
                                                         set: { value in automation.updateAutomation { $0.autoDownload = value } }))
            Picker("Keep per Show", selection: Binding(get: { settings.keepPerShow },
                                                      set: { value in automation.updateAutomation { $0.keepPerShow = value } })) {
                ForEach(PodcastShowPreferences.keepOptions, id: \.self) { Text("\($0) episode\($0 == 1 ? "" : "s")").tag($0) }
            }
            Picker("Storage Limit", selection: Binding(get: { settings.storageLimitMB },
                                                      set: { value in automation.updateAutomation { $0.storageLimitMB = value } })) {
                ForEach(PodcastAutomationSettings.storageOptions, id: \.self) {
                    Text(ByteCountFormatter.string(fromByteCount: Int64($0) * 1_048_576, countStyle: .file)).tag($0)
                }
            }
            if !KyroPodcastAutoDownloads.shared.pending.isEmpty {
                LabeledContent("Waiting", value: "\(KyroPodcastAutoDownloads.shared.pending.count) episodes")
                Button("Cancel Waiting Downloads", role: .destructive) { KyroPodcastAutoDownloads.shared.cancelAll() }
            }
        } header: { Text("Automatic Downloads") } footer: {
            Text("Played automatic downloads and ones beyond the per-show limit are removed. Saved episodes, the playing episode and downloads you started yourself are never removed automatically.")
        }
        .kyroSettingsRowSurface()
        Section {
            LabeledContent("Used", value: ByteCountFormatter.string(fromByteCount: downloads.storage, countStyle: .file))
            NavigationLink("Manage Podcast Storage") {
                List { KyroPodcastDownloadRows() }.navigationTitle("Podcast Storage")
            }
        } header: { Text("Storage") }
        .kyroSettingsRowSurface()
    }
}

// MARK: - Appearance & Discover

struct KyroPodcastAppearanceSettingsSections: View {
    private let library = KyroPodcastLibrary.shared
    private let region = PodcastRegionStore.shared
    private let automation = KyroPodcastAutomation.shared
    private let recommendations = KyroPodcastRecommendationControls.shared
    @State private var confirmingReset = false

    var body: some View {
        KyroAudioThemeSection(selection: library.preferences.theme, kind: .cassette,
                              identifierPrefix: "kyroPodcastTheme", select: library.selectTheme)
        KyroPodcastLibraryLayoutSettingsSection()
        Section("Discover") {
            NavigationLink("Customize Discover") { KyroPodcastCustomizeDiscover() }
            NavigationLink { KyroPodcastRegionPicker() } label: {
                LabeledContent("Discovery Region", value: region.name)
            }
            Toggle("Personalized Recommendations", isOn: Binding(get: { automation.personalizedDiscover },
                                                                  set: automation.setPersonalizedDiscover))
            Button("Refresh Recommendations", action: recommendations.refresh)
                .disabled(!automation.personalizedDiscover)
            Button("Reset Dismissed Recommendations") { confirmingReset = true }
            if let problem = recommendations.problem { Text(problem).font(.footnote) }
        }
        .kyroSettingsRowSurface()
        .confirmationDialog("Reset dismissed recommendations?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset Dismissals", role: .destructive, action: recommendations.reset)
        } message: {
            Text("Shows marked Not Interested can appear again. This does not change your library or listening activity.")
        }
        // Build 153: widget data sharing lives in Settings › Widgets.
        Section {
            NavigationLink { KyroWidgetSettings() } label: {
                LabeledContent("Widgets", value: KyroWidgetPublisher.shared.enabled ? "Sharing On" : "Sharing Off")
            }
        } header: {
            Text("Home Screen Widgets")
        }
        .kyroSettingsRowSurface()
    }
}

// MARK: - Notifications

struct KyroPodcastNotificationSettingsSections: View {
    @State private var problem: String?
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        Section {
            Toggle("New Episode Notifications", isOn: Binding(get: { automation.automation.notifications }, set: { on in
                if on {
                    Task {
                        if await KyroPodcastNotifications.requestPermission() {
                            automation.updateAutomation { $0.notifications = true }
                            KyroNotifications.shared.update { $0.enabled = true }
                            problem = nil
                        } else {
                            problem = "Notifications are turned off for Kyro in iOS Settings."
                        }
                    }
                } else {
                    automation.updateAutomation { $0.notifications = false }
                }
            }))
            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("Only for episodes released after you turn this on, when a refresh finds them.")
        }
        .kyroSettingsRowSurface()
        if !library.shows.isEmpty {
            Section("Shows") {
                ForEach(library.shows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { show in
                    Picker(selection: Binding(get: { automation.preferences(for: show.id).notify },
                                              set: { value in automation.updateShow(show.id) { $0.notify = value } })) {
                        Text("Default").tag(Bool?.none)
                        Text("On").tag(Optional(true))
                        Text("Off").tag(Optional(false))
                    } label: { Text(show.title).lineLimit(1) }
                }
            }
            .kyroSettingsRowSurface()
        }
    }
}

// MARK: - Per-show preferences

struct KyroPodcastShowPreferencesList: View {
    @State private var query = ""
    private let library = KyroPodcastLibrary.shared
    private let automation = KyroPodcastAutomation.shared

    var body: some View {
        let shows = library.shows
            .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        List {
            if library.shows.isEmpty { Text("Subscribe to a show to customize it.").foregroundStyle(.secondary) }
            ForEach(shows) { show in
                NavigationLink { KyroPodcastShowSettingsView(show: show) } label: {
                    HStack(spacing: 10) {
                        KyroPodcastArtwork(url: show.artwork, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(show.title).lineLimit(1)
                            Text(automation.preferences(for: show.id).isDefault ? "Defaults" : "Customized")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search subscriptions")
        .navigationTitle("Per-Show Preferences").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Import & Export

struct KyroPodcastImportExportSections: View {
    @State private var address = ""
    @State private var problem: String?
    @State private var opening: PodcastShowOpeningRequest?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument: KyroPodcastOPMLFile?
    @State private var message: String?
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        Section {
            TextField("https://example.com/feed.xml", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.go).onSubmit(open)
            Button("Open Feed", action: open).disabled(address.isEmpty)
            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Public RSS Feed") } footer: {
            Text("Kyro opens public podcast feeds directly. Private or authenticated feeds aren’t supported.")
        }
        .kyroSettingsRowSurface()
        Section {
            Button("Import OPML", systemImage: "square.and.arrow.down") { importing = true }
            Button("Export OPML", systemImage: "square.and.arrow.up") {
                exportDocument = KyroPodcastOPMLFile(data: PodcastOPML.write(library.shows))
                exporting = true
            }
            .disabled(library.shows.isEmpty)
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("OPML") }
        .kyroSettingsRowSurface()
        .navigationDestination(item: $opening) { KyroPodcastOpeningPage(request: $0) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .kyroPodcastOPML, .data], onCompletion: importFile)
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .kyroPodcastOPML,
                      defaultFilename: "Kyro Podcasts") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    private func open() {
        guard let url = PodcastAddress.url(address) else { problem = PodcastError.invalidURL.localizedDescription; return }
        problem = nil
        opening = .init(title: "Public RSS Feed", artwork: nil, feed: url, appleID: nil, fromDirectory: false)
    }

    private func importFile(_ result: Result<URL, Error>) {
        Task {
            do {
                let url = try result.get()
                let feeds = try await Task.detached(priority: .userInitiated) {
                    let permitted = url.startAccessingSecurityScopedResource()
                    defer { if permitted { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    return try PodcastOPML.read(file.read(upToCount: PodcastOPML.byteLimit + 1) ?? Data())
                }.value
                let before = library.shows.count
                library.importFeeds(feeds)
                message = "Added \(library.shows.count - before) subscriptions. Refresh to load their episodes."
            } catch { message = error.localizedDescription }
        }
    }
}
#endif
