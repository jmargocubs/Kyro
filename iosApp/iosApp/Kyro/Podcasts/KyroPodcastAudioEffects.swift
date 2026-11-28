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
            if let entry, !player.audioProcessingSupported(for: entry) {
                Section {
                    Label("This episode is an HLS stream, which plays without audio effects. Download it to use them.",
                          systemImage: "info.circle").font(.footnote)
                }
            }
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
                let found = player.skipSegments.filter { $0.source != .manual }
                if !found.isEmpty {
                    LabeledContent("Ad Chapters Found", value: "\(found.count)")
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
        let marks = store.segments(for: entry.id, duration: duration)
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
            let others = store.otherVersions(for: entry.id, duration: duration).count
            if others > 0 {
                Text("\(others) mark\(others == 1 ? "" : "s") from a different version of this episode won’t be used.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("Marked Ads in This Episode") } footer: {
            Text("Marked ads are skipped when Skip Ads and Sponsors is on, for this exact audio version only. Adjust in 5-second steps or swipe to remove.")
        }
    }

    private func adjust(_ entry: PodcastEntry, _ mark: PodcastMarkedSegment, start: Double = 0, end: Double = 0) {
        store.update(episodeID: entry.id, id: mark.id, start: mark.start + start, end: mark.end + end)
        player.reloadMarkedSegments()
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
                Button("Undo") { player.undoSkip() }
                    .font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .background(Capsule().fill(KyroModernStyle.crimson))
                    .accessibilityHint("Plays the skipped part")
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
