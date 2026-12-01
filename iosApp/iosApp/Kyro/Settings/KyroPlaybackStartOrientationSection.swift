#if os(iOS)
import SwiftUI
import UIKit

/// Build 164: Settings › Playback › Orientation, on iPhone. Device-local and carried by Settings
/// Backup (`player.startOrientation`); separate from the player's rotation lock.
struct KyroPlaybackStartOrientationSection: View {
    @AppStorage(KyroPlaybackStartOrientation.defaultsKey)
    private var raw = KyroPlaybackStartOrientation.standard.rawValue

    private var selection: Binding<KyroPlaybackStartOrientation> {
        Binding(get: { KyroPlaybackStartOrientation(rawValue: raw) ?? .standard },
                set: { raw = $0.rawValue })
    }

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            Section {
                Picker("Start Movies & Episodes In", selection: selection) {
                    ForEach(KyroPlaybackStartOrientation.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .accessibilityIdentifier("settings.playback.startOrientation")
            } header: {
                Text("Orientation")
                    .foregroundStyle(Color.siloSecondaryText)
            } footer: {
                Text("Landscape turns the screen as a movie or episode opens. Rotate in the player to switch to portrait at any time. The player's rotation lock is separate. Live TV and Sports keep their own behavior.")
            }
            .listRowBackground(Color.siloGroupedCell)
        }
    }
}
#endif
