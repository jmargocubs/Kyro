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
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Autoplay").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Refresh, downloads and notifications (Podcast Settings)

struct KyroPodcastAutomationSections: View {
    private let automation = KyroPodcastAutomation.shared
    private let downloads = KyroPodcastDownloads.shared
    private let refresher = KyroPodcastRefreshCoordinator.shared
    @State private var notificationProblem: String?

    var body: some View {
        let settings = automation.automation
        Section {
            NavigationLink { KyroPodcastAutoplaySettingsView() } label: {
                LabeledContent("Autoplay", value: automation.isAutoplayOn ? automation.autoplay.mode.title : "Off")
            }
        }
        .kyroSettingsRowSurface()
        Section {
            Toggle("Background Refresh", isOn: Binding(get: { settings.backgroundRefresh },
                                                       set: { value in automation.updateAutomation { $0.backgroundRefresh = value } }))
            KyroPodcastRefreshStatusLine()
            Button(refresher.isRunning ? "Refreshing…" : "Refresh All Now") {
                Task { await refresher.refresh(.manual) }
            }
            .disabled(refresher.isRunning)
        } header: { Text("Feed Refresh") } footer: {
            Text("Feeds refresh when you open Podcasts and they are older than the interval above. iOS decides when, or whether, background refresh runs.")
        }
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
            LabeledContent("Used", value: ByteCountFormatter.string(fromByteCount: downloads.storage, countStyle: .file))
            if !KyroPodcastAutoDownloads.shared.pending.isEmpty {
                LabeledContent("Waiting", value: "\(KyroPodcastAutoDownloads.shared.pending.count) episodes")
                Button("Cancel Waiting Downloads", role: .destructive) { KyroPodcastAutoDownloads.shared.cancelAll() }
            }
        } header: { Text("Automatic Downloads") } footer: {
            Text("Uses the Wi-Fi Only setting below. Played automatic downloads and ones beyond the per-show limit are removed. Saved episodes, the playing episode and downloads you started yourself are never removed automatically.")
        }
        .kyroSettingsRowSurface()
        Section {
            Toggle("New Episode Notifications", isOn: Binding(get: { settings.notifications }, set: { on in
                if on {
                    Task {
                        if await KyroPodcastNotifications.requestPermission() {
                            automation.updateAutomation { $0.notifications = true }
                            notificationProblem = nil
                        } else {
                            notificationProblem = "Notifications are turned off for Kyro in iOS Settings."
                        }
                    }
                } else {
                    automation.updateAutomation { $0.notifications = false }
                }
            }))
            if let notificationProblem { Text(notificationProblem).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Notifications") } footer: {
            Text("Only for episodes released after you turn this on, when a refresh finds them. Choose shows in each show's settings.")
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

struct KyroPodcastAutoplayComingUp: View {
    @State private var showingSettings = false
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let choices = automation.isAutoplayOn ? KyroPodcastAutoplayController.upcoming(count: 3) : []
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Autoplay — Coming Up").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Text(automation.isAutoplayOn ? automation.autoplay.mode.title : "Off · playback stops after Up Next")
                        .font(.caption).foregroundStyle(KyroModernStyle.secondary)
                }
                Spacer()
                Toggle("Autoplay", isOn: Binding(get: { automation.isAutoplayOn }, set: { automation.setAutoplay(on: $0) }))
                    .labelsHidden().tint(KyroModernStyle.crimson)
                Button { showingSettings = true } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Autoplay Settings")
            }
            .padding(.horizontal, 20)
            if automation.isAutoplayOn {
                if choices.isEmpty {
                    Text(KyroPodcastPlayer.shared.current == nil && library.queue.entries.isEmpty
                         ? "Play an episode to see what autoplay will choose next."
                         : "No eligible episode right now. Playback stops after Up Next.")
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
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                KyroPodcastAutoplaySettingsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSettings = false } } }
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
