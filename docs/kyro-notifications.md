# Kyro X notifications (Build 151)

Settings › Notifications holds every Kyro alert choice. Podcast Settings › Notifications shows the same Podcasts section, so each choice is stored once.

## Delivery methods

| Alert | Delivery | Works while Kyro is suspended? |
|---|---|---|
| Program reminders (TV Guide) | Local notification scheduled on the iPhone | Yes |
| Sports game reminders and scheduled start | Local notification scheduled from cached ESPN schedules | Yes. Schedule changes are picked up at the next refresh |
| Listening reminders (Radio) | Repeating local notification at a wall-clock time | Yes |
| Game started, final scores | Found during a Kyro refresh | Only when iOS grants background refresh time. Not real time |
| New episodes of followed series | Found during a Kyro refresh (2 requests per series, at most every 3 hours) | Only in background refresh time |
| Requested titles available | Found during a Kyro refresh (My Requests, at most hourly) | Only in background refresh time |
| Kyro X updates | Public Nullsign `source.json`, at most daily | Only in background refresh time |
| Podcast new episodes (Build 144) | Found during a feed refresh | Only in background refresh time |
| Podcast and Silo download finished | Posted when Kyro finishes the download | When the download finishes |
| Silo server notifications | Apple Push (existing Silo pipeline) | Only with a push-capable signature (see below) |

Not offered: live score changes and team news. Both need a server that watches games and pushes changes; Kyro has none and does not poll continuously.

## Rules

- New categories start off. Download alerts were already on and stay on.
- Kyro asks iOS for permission only when an alert is turned on. Silo's existing push registration still asks once a profile signs in, as before Build 151.
- Quiet hours are a local wall-clock range; an end earlier than the start runs overnight. Reminders you set yourself arrive silently in Notification Center. Automatic alerts arrive silently or not at all. Nothing is held for later delivery.
- At most 48 `kyro.alert.*` requests are pending, nearest first. Every preference change recomputes the plan and removes requests that no longer match.
- Program and game reminders use absolute instants, so time-zone travel and daylight saving do not move them. Radio reminders follow local time.
- Guide refreshes move a reminder to its program's new start or cancel it when the program, channel, or provider is gone. Hidden channel categories and excluded music providers silence their reminders.
- Delivered reminders for events that ended more than four hours ago are removed when Kyro becomes active.
- Taps open content through the authenticated deep-link path (`kyro://alert/v1/…`) and never start playback. Payloads carry local reminder IDs or SHA-256 tokens, never feed, stream, or server addresses.
- Followed series belong to one server and profile. Changing profile removes delivered Silo alerts and pending taps.
- Settings Backup group `notifications` exports choices, quiet hours, and followed teams. It never exports push tokens, registration data, followed series, reminders, or delivery history. Restoring does not request permission.

## Remote push feasibility

The existing Silo pipeline (`ApplePushRegistration*`, `SiloNotificationService`) registers an APNs token with the Silo server (`POST /api/v2/devices/push/apple`, gated by `GET /api/v2/devices/push/apple/capabilities`). The server sends the push; the extension fetches display text, and the app syncs `/api/v2/notifications/sync` to refresh Home. The client has no API for choosing which server notification types a profile receives. It requires:

1. A signing profile whose entitlements contain `aps-environment`. Release builds request `production`; sideload re-signing must keep it. Free Apple ID profiles cannot include the Push Notifications capability; a paid Apple Developer Program team is required.
2. Bundle ID `com.cubbiestream.kyro`. The client refuses to register any other topic (`ApplePushRegistrationWire.contractViolation`).
3. The Silo server's APNs provider credentials (key or certificate) for the same team and topic, and the server's push capability reporting `available`.
4. A device test that receives a real push.

Kyro does not embed any provider key. Settings › Notifications › Delivery Status shows the entitlement, bundle ID match, and token result on the device. Remote delivery stays unverified until a signed device receives a push.
