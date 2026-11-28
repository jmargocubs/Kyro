#if os(iOS)
import SwiftUI

struct KyroShortcutFeedback: ViewModifier {
    @Bindable private var inbox = KyroShortcutInbox.shared
    func body(content: Content) -> some View {
        content.alert("Kyro Shortcut", isPresented: Binding(get: { inbox.problem != nil }, set: { if !$0 { inbox.problem = nil } })) {
            Button("OK") { inbox.problem = nil }
        } message: {
            Text(inbox.problem ?? "")
        }
    }
}

struct KyroShortcutsSettings: View {
    private let inbox = KyroShortcutInbox.shared
    var body: some View {
        List {
            Section("Siri phrases") {
                Text("Resume my podcast in Kyro")
                Text("Play radio in Kyro")
                Text("Open sports in Kyro")
                Text("Show new podcasts in Kyro")
                Text("Open TV guide in Kyro")
                Text("Use the app name shown in Shortcuts if it differs from Kyro.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Build a shortcut") {
                Text("In Apple Shortcuts, create a shortcut, choose Add Action, and search for Kyro. Select a destination, media item, playback control, or timer duration. Name the shortcut to run it with Siri.")
                LabeledContent("Podcasts", value: "Resume, play latest, play an episode, add to Up Next")
                LabeledContent("Radio and Live TV", value: "Resume Radio, play a station or favorite channel")
                LabeledContent("Navigation", value: "Open a destination or search your media libraries")
                LabeledContent("Audio controls", value: "Pause, resume, stop, skip, switch stations, sleep timer")
            }
            Section {
                Toggle("Allow Media Choices in Shortcuts",
                       isOn: Binding(get: { inbox.exposeChoices }, set: inbox.setChoices))
            } header: {
                Text("Privacy")
            } footer: {
                Text("Off by default. Enabling this lets Shortcuts display names of subscribed podcasts, available episodes, favorite and recent stations, and favorite channels from an authenticated Automatic profile. Kyro does not share feed addresses, stream addresses, or credentials. Saved shortcuts may retain the name you selected.")
            }
            Section("Opening Kyro and unlocking") {
                Text("Actions open Kyro and require local device authentication. Playback and queue changes require the same active profile. If Kyro asks you to sign in or select a profile, open it first and run the shortcut again.")
                Text("Shortcuts do not start a separate player, run these controls in the background, or bypass the Lock Screen. Apple Shortcuts and Siri must be available for your installation.")
            }
        }
        .navigationTitle("Siri & Shortcuts")
        .siloPageBackground()
    }
}
#endif
