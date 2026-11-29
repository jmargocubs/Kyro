#if os(iOS)
import SwiftUI
import WidgetKit

/// Build 153: Settings › Widgets. One place to share listening data with
/// widgets and see why a widget has no data. Every status is measured in the
/// app; nothing here claims the widget extension can read the shared
/// container, because the app cannot observe that.
@MainActor @Observable
final class KyroWidgetNavigation {
    static let shared = KyroWidgetNavigation()
    var showSettings = false
    func requestSettings() { showSettings = true }
}

struct KyroWidgetSettings: View {
    @State private var installed: [String] = []
    @State private var stored: Date?
    @State private var readable = false
    @State private var refreshing = false
    private var publisher: KyroWidgetPublisher { .shared }

    private var containerAvailable: Bool { KyroWidgetSnapshot.container != nil }

    private var diagnosis: KyroWidgetDiagnosis {
        let status = KyroWidgetStatus(sharing: !publisher.enabled ? .off : (publisher.isAuthorized ? .on : .needsProfile), date: Date())
        return .resolve(containerAvailable: containerAvailable, status: status, snapshotDate: stored,
                        readable: readable, now: Date())
    }

    var body: some View {
        Form {
            Section {
                Toggle("Share Listening Data with Widgets", isOn: Binding(get: { publisher.enabled },
                                                                         set: { publisher.setEnabled($0); Task { await load() } }))
            } footer: {
                Text("Continue Listening, New Releases, Up Next, Statistics and station widgets show on-device data. Launcher and Lock Screen widgets never do.")
            }
            .kyroSettingsRowSurface()

            Section("Status") {
                LabeledContent("Widget Data", value: diagnosis.label)
                if diagnosis != .ready { Text(diagnosis.actionTitle).font(.footnote).foregroundStyle(.secondary) }
                LabeledContent("Personal Data Sharing", value: publisher.enabled ? "On" : "Off")
                LabeledContent("Profile", value: publisher.isAuthorized ? "Allowed" : "Choose Automatic profile selection")
                LabeledContent("App Group (in Kyro)", value: containerAvailable ? "Available" : "Unavailable")
                LabeledContent("Last Update", value: stored.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                if let contents = publisher.lastContents { Text(contents).font(.caption).foregroundStyle(.secondary) }
                if publisher.lastWriteFailed { Text("The last update couldn't be saved.").font(.caption).foregroundStyle(.red) }
                Button(refreshing ? "Refreshing…" : "Refresh Widget Data", systemImage: "arrow.clockwise") {
                    Task {
                        refreshing = true
                        await publisher.refreshNow()
                        await load()
                        refreshing = false
                    }
                }
                .disabled(refreshing)
            }
            .kyroSettingsRowSurface()

            Section {
                if installed.isEmpty { Text("No Kyro widgets are on your Home Screen or Lock Screen.").foregroundStyle(.secondary) }
                ForEach(installed, id: \.self) { Text($0) }
            } header: { Text("Installed Widgets") }
            .kyroSettingsRowSurface()

            Section("About Sharing") {
                Text(containerAvailable
                     ? "Widgets read one small file in the App Group this install was signed for. The widget extension needs that same group. Launcher widgets work either way."
                     : "This install's signing profile does not authorize a Kyro App Group, so personal widgets cannot share data. Launcher widgets still open Kyro. A profile that grants the same App Group to Kyro and the widget extension is required.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .kyroSettingsRowSurface()
        }
        .scrollContentBackground(.hidden)
        .background(SettingsBackdrop())
        .tint(KyroTheme.accentInk)
        .navigationTitle("Widgets").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        if let directory = KyroWidgetSnapshot.container {
            stored = KyroWidgetSnapshot.storedDate(in: directory)
            readable = KyroWidgetSnapshot.read(from: directory) != nil
        } else {
            stored = nil
            readable = false
        }
        let configurations = (try? await WidgetCenter.shared.currentConfigurations()) ?? []
        let titles = Dictionary(uniqueKeysWithValues: KyroWidgetKind.allCases.map { ("kyro.audio." + $0.rawValue, $0.title) })
        installed = Array(Set(configurations.compactMap { titles[$0.kind] })).sorted()
    }
}
#endif
