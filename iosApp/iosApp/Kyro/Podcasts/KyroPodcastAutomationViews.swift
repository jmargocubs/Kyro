#if os(iOS)
import SwiftUI
import UserNotifications

// Build 144: autoplay, per-show, refresh, download, notification and Discover
// layout settings, plus Up Next's "Autoplay — Coming Up" section.

// MARK: - Autoplay settings

struct KyroPodcastAutoplaySettingsView: View {
    private let automation = KyroPodcastAutomation.shared

    var body: some View {
        let settings = automation.autoplay
        Form {
            Section {
                Toggle("Autoplay", isOn: Binding(get: { automation.isAutoplayOn }, set: { automation.setAutoplay(on: $0) }))
            } footer: {
                Text("When an episode finishes and Up Next is empty, Kyro keeps playing. Up Next always plays first.")
            }
            .kyroSettingsRowSurface()
            if automation.isAutoplayOn {
                Section("Continue With") {
                    ForEach(PodcastAutoplayMode.allCases.filter { $0 != .off }) { mode in
                        Button { automation.updateAutoplay { $0.mode = mode } } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.title).foregroundStyle(.primary)
                                    Text(mode.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if settings.mode == mode { Image(systemName: "checkmark").foregroundStyle(KyroTheme.accentInk) }
                            }
                        }
                        .accessibilityAddTraits(settings.mode == mode ? .isSelected : [])
                    }
                }
                .kyroSettingsRowSurface()
                if settings.mode.isSameShow {
                    Section {
                        Picker("When the Show Runs Out", selection: Binding(get: { settings.fallback },
                                                                            set: { value in automation.updateAutoplay { $0.fallback = value } })) {
                            ForEach(PodcastAutoplayFallback.allCases) { Text($0.title).tag($0) }
                        }
                    } footer: { Text("Used when no eligible episode of the same show remains.") }
                    .kyroSettingsRowSurface()
                }
                Section {
                    Picker("Recent Releases", selection: Binding(get: { settings.windowDays },
                                                                set: { value in automation.updateAutoplay { $0.windowDays = value } })) {
                        ForEach(PodcastAutoplaySettings.windows, id: \.self) { Text("Last \($0) Days").tag($0) }
                    }
                    Toggle("Skip Completed Episodes", isOn: Binding(get: { settings.skipCompleted },
                                                                     set: { value in automation.updateAutoplay { $0.skipCompleted = value } }))
                } footer: {
                    Text("Subscription autoplay picks from episodes released in this window. Shows can opt out in their Show Settings.")
                }
                .kyroSettingsRowSurface()
            }
            KyroPodcastShowAutoplayOverrides()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Autoplay & Queue").navigationBarTitleDisplayMode(.inline)
    }
}

/// Build 146: per-show autoplay choices, listed with the global ones. Each
/// opens the show's existing settings.
private struct KyroPodcastShowAutoplayOverrides: View {
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let customized = library.shows.filter {
            let prefs = automation.preferences(for: $0.id)
            return prefs.autoplayMode != nil || prefs.autoplayFallback != nil || prefs.includeInSubscriptionAutoplay != nil
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        Section {
            ForEach(customized) { show in
                let prefs = automation.preferences(for: show.id)
                NavigationLink { KyroPodcastShowSettingsView(show: show) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(show.title).lineLimit(1)
                        Text((prefs.autoplayMode ?? automation.autoplay.mode).title
                             + (prefs.includeInSubscriptionAutoplay == false ? " · Excluded from subscription autoplay" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            NavigationLink("Choose a Show") { KyroPodcastShowPreferencesList() }
        } header: { Text("Per-Show Autoplay") } footer: {
            Text("A show’s own choice replaces the setting above for its episodes.")
        }
        .kyroSettingsRowSurface()
    }
}

struct KyroPodcastRefreshStatusLine: View {
    private let automation = KyroPodcastAutomation.shared
    private let refresher = KyroPodcastRefreshCoordinator.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let status = automation.refresh
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if refresher.isRunning || library.isRefreshing { ProgressView().controlSize(.small) }
                Text(text(status)).font(.footnote).foregroundStyle(.secondary)
            }
            if !status.failures.isEmpty, !refresher.isRunning {
                let names = status.failures.keys.compactMap { id in library.shows.first { $0.id == id }?.title }.sorted()
                Text("Couldn’t refresh: " + names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : ""))
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Retry") { Task { await refresher.refresh(.manual) } }.font(.footnote.weight(.semibold))
            }
        }
    }

    private func text(_ status: KyroPodcastAutomation.RefreshStatus) -> String {
        if refresher.isRunning || library.isRefreshing { return "Refreshing feeds…" }
        guard let date = status.lastSuccess else { return "Not refreshed yet" }
        return "Updated " + date.formatted(.relative(presentation: .named))
    }
}

// MARK: - Show settings

struct KyroPodcastShowSettingsView: View {
    let show: PodcastShow
    @Environment(\.dismiss) private var dismiss
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let prefs = automation.preferences(for: show.id)
        let global = library.preferences
        Form {
            Section("Autoplay") {
                Picker("After an Episode", selection: binding(\.autoplayMode)) {
                    Text("Default (\(automation.autoplay.mode.title))").tag(PodcastAutoplayMode?.none)
                    ForEach(PodcastAutoplayMode.allCases) { Text($0.title).tag(Optional($0)) }
                }
                if (prefs.autoplayMode ?? automation.autoplay.mode).isSameShow {
                    Picker("When the Show Runs Out", selection: binding(\.autoplayFallback)) {
                        Text("Default (\(automation.autoplay.fallback.title))").tag(PodcastAutoplayFallback?.none)
                        ForEach(PodcastAutoplayFallback.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                }
                Picker("Subscription Autoplay", selection: binding(\.includeInSubscriptionAutoplay)) {
                    Text("Default (Included)").tag(Bool?.none)
                    Text("Included").tag(Optional(true))
                    Text("Excluded").tag(Optional(false))
                }
            }
            .kyroSettingsRowSurface()
            Section("Playback") {
                Picker("Speed", selection: binding(\.speed)) {
                    Text("Default (\(global.speed.formatted())×)").tag(Double?.none)
                    ForEach(PodcastPreferences.speeds, id: \.self) { Text($0.formatted() + "×").tag(Optional($0)) }
                }
                Picker("Skip Back", selection: binding(\.back)) {
                    Text("Default (\(global.back) s)").tag(Int?.none)
                    ForEach(PodcastPreferences.skips, id: \.self) { Text("\($0) seconds").tag(Optional($0)) }
                }
                Picker("Skip Forward", selection: binding(\.forward)) {
                    Text("Default (\(global.forward) s)").tag(Int?.none)
                    ForEach(PodcastPreferences.skips, id: \.self) { Text("\($0) seconds").tag(Optional($0)) }
                }
                Picker("Episode Order", selection: binding(\.sort)) {
                    Text("Default (Newest)").tag(String?.none)
                    ForEach(PodcastEpisodeSortName.all, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            .kyroSettingsRowSurface()
            Section("Downloads and Notifications") {
                Picker("Download New Episodes", selection: binding(\.autoDownload)) {
                    Text("Default (\(automation.automation.autoDownload ? "On" : "Off"))").tag(Bool?.none)
                    Text("On").tag(Optional(true))
                    Text("Off").tag(Optional(false))
                }
                Picker("Keep Downloaded", selection: binding(\.keepDownloads)) {
                    Text("Default (\(automation.automation.keepPerShow))").tag(Int?.none)
                    ForEach(PodcastShowPreferences.keepOptions, id: \.self) { Text("\($0) episode\($0 == 1 ? "" : "s")").tag(Optional($0)) }
                }
                Picker("New Episode Notifications", selection: binding(\.notify)) {
                    Text("Default (\(automation.automation.notifications ? "On" : "Off"))").tag(Bool?.none)
                    Text("On").tag(Optional(true))
                    Text("Off").tag(Optional(false))
                }
            }
            .kyroSettingsRowSurface()
            // Build 145: audio effects and skipping for this show.
            KyroPodcastAudioEffectsSections(showID: show.id)
            Section {
                Picker("Skip Ads and Sponsors", selection: binding(\.skipSegments)) {
                    Text("Default (\(automation.audio.skipSegments ? "On" : "Off"))").tag(Bool?.none)
                    Text("On").tag(Optional(true))
                    Text("Off").tag(Optional(false))
                }
                Picker("Skip Intro", selection: binding(\.introSkip)) {
                    Text("Default (\(automation.audio.introSkip == 0 ? "Off" : "\(automation.audio.introSkip) s"))").tag(Int?.none)
                    ForEach(PodcastAudioSettings.lengthOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag(Optional($0)) }
                }
                Picker("Skip Outro", selection: binding(\.outroSkip)) {
                    Text("Default (\(automation.audio.outroSkip == 0 ? "Off" : "\(automation.audio.outroSkip) s"))").tag(Int?.none)
                    ForEach(PodcastAudioSettings.lengthOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag(Optional($0)) }
                }
            } header: { Text("Skipping") }
            .kyroSettingsRowSurface()
            Section {
                Button("Reset to Defaults", role: .destructive) {
                    automation.resetShow(show.id)
                    KyroPodcastPlayer.shared.applyShowPreferences()
                }
                .disabled(prefs.isDefault)
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Show Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    private func binding<T: Hashable>(_ key: WritableKeyPath<PodcastShowPreferences, T?>) -> Binding<T?> {
        Binding(get: { automation.preferences(for: show.id)[keyPath: key] }, set: { value in
            automation.updateShow(show.id) { $0[keyPath: key] = value }
            if KyroPodcastPlayer.shared.current?.episode.showID == show.id { KyroPodcastPlayer.shared.applyShowPreferences() }
        })
    }
}

// MARK: - Customize Discover

struct KyroPodcastCustomizeDiscover: View {
    @Environment(\.dismiss) private var dismiss
    private let automation = KyroPodcastAutomation.shared

    var body: some View {
        let arrangement = automation.discover
        List {
            Section {
                ForEach(arrangement.order) { section in
                    Toggle(isOn: Binding(get: { arrangement.isVisible(section) }, set: { on in
                        automation.updateDiscover { if on { $0.hidden.remove(section) } else { $0.hidden.insert(section) } }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.title)
                            if section.usesNetwork {
                                Text("Loads public Apple Podcasts data").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onMove { source, destination in
                    automation.updateDiscover { $0.order.move(fromOffsets: source, toOffset: destination) }
                }
            } footer: {
                Text("Hidden sections load nothing. Search and the Discover, Library and Up Next sections are always available.")
            }
            Section {
                Button("Reset to Default") { automation.resetDiscover() }
                    .disabled(arrangement == .standard)
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Customize Discover").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

// MARK: - Up Next: autoplay

/// Predictions after the manual queue. Build 146: read-only about the mode;
/// autoplay is configured in Podcast Settings, under Autoplay & Queue.
struct KyroPodcastAutoplayComingUp: View {
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let anchor = KyroPodcastAutoplayController.anchor
        let override = anchor.flatMap { automation.preferences(for: $0.episode.showID).autoplayMode }
        let mode = override ?? automation.autoplay.mode
        let choices = KyroPodcastAutoplayController.upcoming(count: 3)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Autoplay — Coming Up").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text((mode == .off ? "Off · playback stops after Up Next" : mode.title)
                     + (override == nil ? "" : " · set for \(anchor?.showTitle ?? "this show")"))
                    .font(.caption).foregroundStyle(KyroModernStyle.secondary)
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 20)
            if mode != .off {
                if choices.isEmpty {
                    Text(anchor == nil ? "Play an episode to see what’s next."
                         : "Nothing eligible. Playback stops after Up Next.")
                        .font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
                }
                ForEach(choices, id: \.entry.id) { choice in
                    KyroPodcastSuggestionRow(choice: choice).padding(.horizontal, 20)
                }
                if !automation.dismissed.isEmpty {
                    Button("Restore Skipped Suggestions") { automation.restoreSuggestions() }
                        .font(.footnote.weight(.semibold)).padding(.horizontal, 20)
                }
            }
        }
    }
}

private struct KyroPodcastSuggestionRow: View {
    let choice: PodcastAutoplayChoice
    private let library = KyroPodcastLibrary.shared
    private let automation = KyroPodcastAutomation.shared

    var body: some View {
        HStack(spacing: 10) {
            KyroPodcastEpisodeLink(entry: choice.entry) {
                HStack(spacing: 10) {
                    KyroPodcastArtwork(url: choice.entry.artwork, size: 52, decodeSize: 104)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(choice.entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(choice.entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        Label(choice.reason.label, systemImage: "sparkles").font(.caption2).foregroundStyle(KyroModernStyle.tertiary)
                        KyroPodcastStatusBadge(entry: choice.entry)
                        KyroPodcastStatusProgress(entry: choice.entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Menu {
                Button("Add to Up Next", systemImage: "text.badge.plus") {
                    library.enqueue(choice.entry, currentID: KyroPodcastPlayer.shared.current?.id)
                }
                Button("Skip Suggestion", systemImage: "forward") { automation.dismissSuggestion(choice.entry.id) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(KyroModernStyle.secondary).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Suggestion Actions")
        }
        .padding(10)
        .background(KyroModernStyle.card(cornerRadius: 14).opacity(0.7))
    }
}
#endif
