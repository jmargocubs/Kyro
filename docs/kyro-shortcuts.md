# Siri & Shortcuts on Kyro iOS

Build 150 registers native App Intents in the iOS app. It does not add a SiriKit Intents extension, an entitlement, a new App Group, a player, or a network service. Build 149 widgets keep their existing extension, URLs, and shared-container requirements.

## Use Shortcuts

Open **Kyro Settings → Siri & Shortcuts**. To pick specific shows, episodes, stations or channels, enable **Allow Media Choices in Shortcuts** and open Kyro under an authenticated Automatic profile first. In Apple Shortcuts, add a Kyro action and choose its parameters. Name the shortcut to invoke it with Siri. Saved choices can become unavailable if the source is removed, hidden, or no longer belongs to the active profile.

| Action | Parameters or behavior |
| --- | --- |
| Open Kyro Destination | Home, Movies, Series, Continue Watching, Sports Hub, Live TV, TV Guide, Favorites, Podcasts, Podcast Library, New Releases, Up Next, Listening Statistics, Radio, Internet Radio, SiriusXM, Music Choice, Stingray Music |
| Resume Podcast | The current or most recently unfinished episode |
| Play Latest Podcast Episode | A subscribed show; selects its latest available cached unfinished episode |
| Play Podcast Episode / Add Episode to Up Next | A searchable local episode; Add appends without starting playback or reordering the queue |
| Resume Last Radio Station | Most recent available station across Internet Radio and IPTV Music |
| Play Radio Station | A favorite or recent station; searchable by display name and source |
| Play Favorite Live TV Channel | A visible, playable favorite channel in the active catalogue |
| Control Kyro Audio | Pause, resume, stop, configured podcast skip forward/backward, or previous/next in the current Radio list |
| Set Audio Sleep Timer | 15, 30, 45, 60 or 90 minutes; 0 clears. Podcasts accept −1 for end of episode; Radio accepts 120 minutes |
| Search | Existing in-app search action, with the search term supplied by Siri or Shortcuts |

Predefined App Shortcuts phrases use the registered app name: “Resume my podcast in Kyro,” “Play radio in Kyro” (resumes the last station), “Open sports in Kyro,” “Show new podcasts in Kyro,” “Open TV guide in Kyro,” and the existing Search phrases. These are registered phrases, not open-ended conversational commands. Other actions can be used in named user-created shortcuts.

## Foreground, privacy, and signing

The new actions open Kyro and require [local device authentication](https://developer.apple.com/documentation/appintents/intentauthenticationpolicy). The root consumes a short-lived one-shot command through the same inbox as widget and app deep links. It checks the current profile and does not replay playback or queue changes across a sign-in or profile challenge. The initial Siri response acknowledges opening the app; unavailable actions are reported in Kyro, not as successful playback. Transport and timers apply only to the current Podcast or Radio owner, not unrelated video or audiobook sessions.

Entity choices are off by default. Query results use display names, source labels and profile-scoped opaque IDs, and are limited to available local catalogue windows. They do not contain streams, RSS addresses, authentication material, or raw history. Turning off choices stops Kyro from supplying them; Apple Shortcuts may retain selections it already saved.

The build uses [App Intents](https://developer.apple.com/documentation/appintents/appintent), not a legacy SiriKit extension. [Apple’s Siri capability documentation](https://developer.apple.com/documentation/xcode/configuring-siri-support) describes the SiriKit entitlement separately. Build 150 does not request it or change signed entitlements. An unsigned compile can verify generated intent metadata but cannot verify Siri discovery, OS authorization, or behavior after sideloading. Changed bundle identity, missing extension provisioning, or device/Siri settings can affect the combined update. See the [widget signing notes](kyro-widgets.md) for the independent App Group requirement.

## Physical-device acceptance

1. Verify Kyro’s actions and preset phrases appear after signing and installation. Run a named station shortcut and an episode shortcut from a cold launch.
2. Try navigation, Search, Guide and Continue Watching. Confirm playback, queue edits and timers do not run through a device lock or profile challenge.
3. Test entity search with opt-in on and off. Switch profile, remove a subscription or favorite, and hide an IPTV source; stale choices must not play.
4. Verify active and paused resume, manual queue order, configured skips, station neighbors, timers, and playback exclusivity when switching among Radio, Podcasts and Live TV.
5. Verify all seven widgets still appear and their launch routes still work under a signer that preserves the extension and App Group.
