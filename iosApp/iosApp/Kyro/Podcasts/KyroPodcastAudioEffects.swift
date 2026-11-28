#if os(iOS)
import SwiftUI

// Build 145: one compact Audio Effects control in every podcast player theme,
// backed by the same store as Podcast Settings.

struct KyroPodcastAudioEffectsButton: View {
    var tint: Color = .white
    var accent: Color = KyroModernStyle.crimson
    var size: CGFloat = 24
    @State private var presented = false
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        let active = player.audioProfile.needsTap || player.skipPolicy.segmentsEnabled
        Button { presented = true } label: {
            Image(systemName: active ? "waveform.badge.magnifyingglass" : "waveform")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? accent : tint)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Audio Effects")
        .accessibilityValue(active ? "On" : "Off")
        .sheet(isPresented: $presented) {
            NavigationStack { KyroPodcastAudioEffectsSheet() }
                .presentationDetents([.medium, .large])
        }
    }
}

struct KyroPodcastAudioEffectsSheet: View {
    enum Scope: String, CaseIterable, Identifiable { case show = "This Show", all = "All Shows"; var id: String { rawValue } }
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Scope = .show
    private let player = KyroPodcastPlayer.shared
    private let automation = KyroPodcastAutomation.shared
    private let library = KyroPodcastLibrary.shared
    private let store = KyroPodcastSegmentStore.shared

    var body: some View {
        let entry = player.current
        let showID = entry.map(\.episode.showID)
        let subscribed = showID.map { id in library.shows.contains { $0.id == id } } ?? false
        Form {
            KyroPodcastAudioStatusSection()
            if subscribed {
                Section {
                    Picker("Apply To", selection: $scope) { ForEach(Scope.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                }
            }
            KyroPodcastAudioEffectsSections(showID: subscribed && scope == .show ? showID : nil)
            Section {
                Toggle("Skip Ads and Sponsors", isOn: Binding(get: { player.skipPolicy.segmentsEnabled }, set: { value in
                    if subscribed && scope == .show, let showID { automation.updateShow(showID) { $0.skipSegments = value } }
                    else { automation.updateAudio { $0.skipSegments = value } }
                }))
                if subscribed, let showID {
                    Picker("Skip Intro", selection: Binding(get: { automation.preferences(for: showID).introSkip ?? automation.audio.introSkip },
                                                           set: { value in automation.updateShow(showID) { $0.introSkip = value } })) {
                        ForEach(PodcastAudioSettings.lengthOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) }
                    }
                    Picker("Skip Outro", selection: Binding(get: { automation.preferences(for: showID).outroSkip ?? automation.audio.outroSkip },
                                                           set: { value in automation.updateShow(showID) { $0.outroSkip = value } })) {
                        ForEach(PodcastAudioSettings.lengthOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) }
                    }
                }
            } header: { Text("Skipping") } footer: {
                Text("Intro and outro lengths apply to this show. A resumed episode never skips its intro again.")
            }
            if let entry, player.currentDuration > 0 { markSection(entry) }
            Section {
                NavigationLink("All Podcast Settings") { KyroPodcastSettings() }
            }
        }
        .navigationTitle("Audio Effects").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    @ViewBuilder
    private func markSection(_ entry: PodcastEntry) -> some View {
        let duration = player.currentDuration
        let sameLength = store.segments(for: entry.id, duration: duration)
        let trust = { (mark: PodcastMarkedSegment) in
            mark.trust(duration: duration, current: player.audioIdentity, session: player.sessionMarks)
        }
        let marks = sameLength.filter { trust($0) != .otherVersion }
        Section {
            if let start = player.markStart {
                Text("Ad starts at \(KyroModernStyle.time(start)). Play to its end, then mark the end.").font(.footnote)
                Button("Mark Ad End Here") { player.markAdEnd() }
                Button("Cancel Marking", role: .cancel) { player.cancelMark() }
            } else {
                Button("Mark Ad Start Here") { player.markAdStart() }
            }
            ForEach(marks) { mark in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(KyroModernStyle.time(mark.start)) – \(KyroModernStyle.time(mark.end))").font(.subheadline.monospacedDigit())
                    if trust(mark) == .verified {
                        Text("Skips automatically on this audio").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Unverified: Kyro asks before skipping").font(.caption).foregroundStyle(.secondary)
                        if player.audioIdentity != nil {
                            Button("Confirm for This Download") { player.confirmMark(mark.id) }
                                .font(.caption.weight(.semibold)).buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        Stepper("Start", onIncrement: { adjust(entry, mark, start: 5) }, onDecrement: { adjust(entry, mark, start: -5) })
                            .labelsHidden()
                        Text("Start").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Stepper("End", onIncrement: { adjust(entry, mark, end: 5) }, onDecrement: { adjust(entry, mark, end: -5) })
                            .labelsHidden()
                        Text("End").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Remove", role: .destructive) {
                        store.remove(episodeID: entry.id, id: mark.id)
                        player.reloadMarkedSegments()
                    }
                }
            }
            let others = store.otherVersions(for: entry.id, duration: duration).count + sameLength.count - marks.count
            if others > 0 {
                Text("\(others) mark\(others == 1 ? "" : "s") from a different version of this episode won’t be used.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("Marked Ads in This Episode") } footer: {
            Text("With Skip Ads and Sponsors on, a mark skips automatically only on the same downloaded file, or during the playback you marked it in. A stream or another download of the same length shows a Skip button instead, because ads can change without changing the length. Adjust in 5-second steps or swipe to remove.")
        }
    }

    private func adjust(_ entry: PodcastEntry, _ mark: PodcastMarkedSegment, start: Double = 0, end: Double = 0) {
        store.update(episodeID: entry.id, id: mark.id, start: mark.start + start, end: mark.end + end)
        player.reloadMarkedSegments()
    }
}

/// Build 146: what audio processing and skipping are doing now. Read-only; it
/// refreshes once a second and only while this section is on screen.
struct KyroPodcastAudioStatusSection: View {
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    processing
                    Divider()
                    skipping
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } header: { Text("Status Now") } footer: {
            Text("Counts cover the time since Kyro opened. Silence time saved is calculated from the faster playback during pauses.")
        }
        .kyroSettingsRowSurface()
    }

    @ViewBuilder
    private var processing: some View {
        let status = player.audioStatus()
        let profile = player.audioProfile
        Label(title(status), systemImage: symbol(status))
            .font(.subheadline.weight(.semibold))
        Text(detail(status)).foregroundStyle(.secondary)
        if status == .active {
            if profile.voiceBoost { row("Voice Boost", "Processing") }
            if profile.normalize { row("Volume Normalization", String(format: "%+.1f dB now", player.normalizationGain)) }
            if profile.trimSilence != .off { row("Trim Silence", player.isTrimmingNow ? "Speeding through a pause" : "Listening for pauses") }
        }
        row("Silence time saved", saved(player.sessionSilenceSaved))
    }

    @ViewBuilder
    private var skipping: some View {
        let policy = player.skipPolicy
        let eligible = player.skipSegments.filter { policy.kinds.contains($0.kind) }
        let chapters = eligible.filter { $0.source != .manual }.count
        let marks = eligible.count - chapters
        Text(policy.segmentsEnabled ? "Ad skipping is on" : "Ad skipping is off").font(.subheadline.weight(.semibold))
        if player.current == nil {
            Text("Segments are checked when an episode plays.").foregroundStyle(.secondary)
        } else if !player.segmentsLoaded {
            Text("Checking this episode’s chapters…").foregroundStyle(.secondary)
        } else {
            row("Publisher-labeled ad chapters here", "\(chapters)")
            row("Your verified marks here", "\(marks)")
            if chapters + marks == 0 {
                Text("No segments in this episode can skip automatically. Kyro doesn’t recognize ads on its own; it uses chapters the publisher labels and segments you mark.")
                    .foregroundStyle(.secondary)
            }
        }
        let tally = player.skipTally
        row("Chapters skipped", "\(tally.chapters)")
        row("Marked segments skipped", "\(tally.marked)")
        if tally.undone > 0 { row("Skips undone", "\(tally.undone)") }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func saved(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds)) s" : KyroPodcastSettings.duration(seconds)
    }

    private func title(_ status: PodcastAudioStatus) -> String {
        switch status {
        case .disabled: "Audio effects off"
        case .waiting: "Enabled, waiting for audio"
        case .active: "Processing audio"
        case .unsupported: "Not available for this audio"
        }
    }

    private func symbol(_ status: PodcastAudioStatus) -> String {
        switch status {
        case .disabled: "circle.slash"
        case .waiting: "hourglass"
        case .active: "waveform.circle.fill"
        case .unsupported: "exclamationmark.triangle"
        }
    }

    private func detail(_ status: PodcastAudioStatus) -> String {
        switch status {
        case .disabled: return "Voice Boost, Volume Normalization and Trim Silence are off for what’s playing."
        case .waiting:
            if player.isExternalPlayback { return "AirPlay is playing this on the receiver, so no audio is passing through the effects." }
            return player.current == nil ? "Play a podcast episode to start processing."
                : "Effects apply once audio is playing through them."
        case .active: return player.current.map { "Applied to “\($0.episode.title)”." } ?? ""
        case .unsupported: return "This stream plays unprocessed. HLS streams can’t use effects; a downloaded episode usually can."
        }
    }
}

/// "Skipped Ad · Undo" for a few seconds after a skip.
struct KyroPodcastSkipNoticeView: View {
    /// The app-level copy steps aside while the full player shows its own.
    var hiddenWhilePlayerOpen = false
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        if let notice = player.skipNotice, !(hiddenWhilePlayerOpen && player.isShowingNowPlaying) {
            HStack(spacing: 12) {
                Image(systemName: "forward.end.fill").foregroundStyle(KyroModernStyle.crimson)
                Text(notice.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer(minLength: 8)
                Button(notice.offer ? "Skip" : "Undo") { notice.offer ? player.acceptSkipOffer() : player.undoSkip() }
                    .font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .background(Capsule().fill(KyroModernStyle.crimson))
                    .accessibilityHint(notice.offer ? "Skips your marked segment" : "Plays the skipped part")
                Button { player.dismissNotice() } label: { Image(systemName: "xmark").foregroundStyle(.white.opacity(0.7)).frame(width: 32, height: 36) }
                    .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.88)).overlay(Capsule().strokeBorder(Color.white.opacity(0.12))))
            .padding(.horizontal, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }
}
#endif
