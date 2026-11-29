# Kyro iOS widgets

Build 149 adds the iOS 18 WidgetKit extension `com.cubbiestream.kyro.Widgets`. The existing Downloads Live Activity and notification extension are unchanged apart from their version. The app and the new extension use separate executables; only the app can play audio.

## Signing and sideloading

The standard iOS app entitlements already declare `group.com.cubbiestream.kyro`. The widget declares that same group and no keychain or push entitlements. Both signed products need provisioning that authorizes the exact same group, and the extension bundle identifier must remain a child of the final app bundle identifier. Update the signing configuration for both targets together if using a different team, identifier or group. Build 154 reads the Kyro group from the signed entitlements and the embedded provisioning profile, then tries the canonical identifier first. A signer that rewrites the group to another `com.cubbiestream.kyro` identifier is followed. A profile that authorizes no Kyro App Group leaves the container unavailable; the app cannot create one.

The personal iOS entitlement file does not declare an App Group. An unsigned compile or IPA does not demonstrate that a later signer will preserve the extension, register the group, or authorize both binaries. A signer may strip the group, rewrite identifiers, omit the extension, or reject installation. If signing can retain the extension but not the group, sign both without the group (the extension entitlement path is separately overridable via `KYRO_WIDGET_ENTITLEMENTS`); launch shortcuts do not need a shared container. A missing or unreadable container never falls back to exporting data elsewhere. The widget may not appear at all if the signer removes the extension.

See Apple's [App Group and widget privacy guidance](https://developer.apple.com/documentation/widgetkit/developing-a-widgetkit-strategy) and [widget deep-link guidance](https://developer.apple.com/documentation/widgetkit/linking-to-specific-app-scenes-from-your-widget-or-live-activity). Neither establishes whether a specific sideloading client preserves the required signing or extension.

## Data, navigation, and refresh

Personal data is off by default. Enable it in **Podcast Settings → Appearance & Discover → Home Screen Widgets**. Kyro publishes only while an authenticated profile is visible and Profile Selection is set to Automatic. Turning off sharing, leaving the authenticated profile, or choosing a stricter profile policy removes the snapshot and requests timeline invalidation if a snapshot was present. WidgetKit owns cached rendering, so invalidation is not a promise of immediate erasure from the screen.

The app replaces one size-limited JSON snapshot atomically in the App Group. It contains bounded display text, app-local opaque action IDs, small thumbnails made from existing cached artwork, and summaries of local playback state. It excludes resource addresses, keys, account details and raw databases. It is excluded from Settings Backup and device backup. Home Screen content is marked privacy-sensitive. Lock Screen widgets never read the personal snapshot: they show named shortcuts only.

Refreshes are event-driven and coalesced. While data is enabled, the app attempts writes at most once per minute during ordinary use and requests a normal WidgetKit reload at most every fifteen minutes. Privacy and visibility invalidations can bypass that interval. There is no playback clock in the extension. WidgetKit decides when timelines refresh; a snapshot is considered stale after six hours and the weekly summary expires at the calendar-week boundary. Offline or uncached artwork falls back to a symbol.

Small and Lock Screen widgets open the corresponding app destination. Where there is room, row links open episode details, launch Kyro and resume the selected episode or station, or open a specific Radio collection. The same app deep-link dispatcher is the starting point for future Siri and Shortcuts work. Build 149 does not offer background playback App Intents, and the extension does not start players. The app checks the active profile and re-resolves playback links from current eligible state before handing them to the existing playback owners.

## Physical acceptance

- Install a future signed build and verify app and extension provisioning and shared-container access. Also test a supported no-group configuration with the extension retained.
- Add each size; check full color, system tint, VoiceOver, and a locked phone. Lock Screen widgets must not reveal names, artwork, statistics or station history.
- Verify opt-in, then opt out or switch profile. Check that personalized timelines are invalidated and links cannot start playback after a profile challenge.
- Compare widget counts and totals with the app; try downloads, queue changes, autoplay, an empty queue, new releases, stale data, and weekly rollover.
- Test same-episode and same-station taps while already active and paused, switching between Radio and Podcasts, and hiding an IPTV provider or category.
