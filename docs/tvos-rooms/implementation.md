# Apple TV Rooms — Experimental 1

Rooms is an optional tvOS layout on `kyro/tvos-rooms`. **Standard is the default.**
On Apple TV, choose **Settings → General → Top Menu → Rooms (Experimental)**.
Both layouts use the same local preferences, profiles, libraries, favorites, server
history and providers. The toggle writes one device-local preference; it does not
perform a migration or sync a new setting to other devices.

See the [baseline and design audit](audit.md) and the [four-room preview](preview.html).
The preview depicts the layout with fictitious data; it is not device evidence.

## What shipped in this source branch

| Room | Implementation |
|---|---|
| Home | The existing full-width Skyline marquee, focus-driven artwork and lazy horizontal shelves. Continue Watching, Next Up, featured or personalized rows appear in the server's order when configured. Details and the existing quick-play/continue actions remain available. No speculative network-built sports or channel shelves. |
| Watch | Movies and Series link to the corresponding Silo libraries; mixed libraries keep the selected category scope. Direct library cards browse the unfiltered library, including mixed and custom-named libraries. Each library has Recommended, Browse and its own Collections. For You, Watchlist, Favorites, My Collections, History, Calendar and capability-gated Requests sit here, not on the top bar. Playback and title pages use the existing routes. |
| Live | Live TV and Sports Hub sit together without conflating their catalogs. Live TV keeps provider setup, channels, favorites, categories, channel search, programme information and its existing guide. Sports keeps the existing filters, schedule and playback links. |
| Listen | The existing Silo audiobook libraries, including their native detail, chapters and resume flows. An active audiobook exposes Now Playing and reopens the current player without starting a second session. No placeholder Radio, Podcasts or server music buttons. |
| Utilities | Existing Search, Settings and profile controls stay on the single top menu. Existing Siri Search, app routing, and playback presentations remain in the same shell. No Library tab and no sidebar. |

Room destinations are ordinary native buttons with stable identities. Select commits;
the room cards do not act on dwell or intercept direction presses. Neutral white
focus contrasts against the existing Kyro palette; crimson stays available for
playback/progress states. Headers use TV-sized typography and the existing safe-area
insets; room cards clamp long names to two lines. Empty Listen or a removed library
leaves a focusable status rather than an inert screen.

## Platform parity and deliberate limits

| Function | Accepted tvOS (104) | iOS Rooms (`42f9cd1d`) | tvOS Rooms Experimental 1 |
|---|---|---|---|
| Cinematic Home and fast resume | Skyline shelves and title marquee | Resume-first hero, provider/audio/sport shelves, custom order | Reuses TV Home and its native artwork/scroll model; preserves server order. The iPhone provider shelves need a TV data and focus pass. |
| Movies, Series, Watchlist, For You, title details, favorites | Existing TV views | Watch | Reused; reached from Watch. No provider movie or series entry was added. The accepted Build 104 Standard code already contains legacy IPTV VOD paths; this branch doesn't change their data or add them to Rooms. |
| Server categories, collections and named libraries | Library cascade and scoped server pages | Watch and the grouped sidebar | Reused server pages. Browse can be scoped to Movies or Series without flattening a mixed library. |
| Live channels, Favorites, provider management, EPG | TV control row, grid and player | Live TV with its own guide/player | Reused. No provider import, EPG query, favorites or player changes. |
| Sports and upcoming games | Native Sports Hub | Sports section, Home shelves | Native Sports Hub under Live; no extra feed polling from Home. |
| Catch-up, Start Over, Return to Live, archive seeking | No verified archive path in this baseline | Build 166 provider-addressed replay and timeline; provider playback was explicitly unverified in the reference report | Not offered. Needs a TV-specific feature stage and provider/engine verification. |
| Compact quality and per-quality replay | Channel/stream stats, no verified in-place archive variant switch | Quality popover for separate provider channels, gated availability | Existing stats unchanged; no new quality or replay control. |
| Audiobooks | TV audiobook detail and audio player; no required root | Not the Radio/Podcasts feature set | Reused under Listen, including the active-session shortcut. |
| Radio, Internet Radio, IPTV Radio, SiriusXM, Music Choice, iHeartRadio, custom sources | No equivalent supported TV shelves or player flow in Build 104 | Radio features and source-dependent stations/metadata | Separate audio port. Do not treat live channel listings as an audio integration. |
| Podcasts, followed shows, unfinished episodes, Most Listened, listening statistics | No tvOS podcast flow | Podcast discovery/library, player and activity; Radio history/stats | Separate port. iOS player, lifecycle, and background controls are not drop-in TV UI. |
| Letterboxd selected-member ratings/reviews/activity | Absent | Optional, off until configured | Deferred. Reusable RSS parser, matching, cancellation and cache policy; needs TV-specific setup, scoped profile integration, detail and discovery UI. No login, social tab, watchlist, site-wide feeds or request on TV. |
| Visibility | Server permissions and capability checks | Per-feature toggles across surfaces | TV library access and Requests capability respected. Layout only; iOS per-feature toggle store isn't merged. |
| Other clients | — | Existing separate iOS work | Android, Roku and Web require no change for this Apple TV shell. Server contracts unchanged. |

### Build 166 TV design follow-up

If replay passes hardware tests, use a native-focus programme panel next to an
inset playback region. The programme list would use stable channel/programme IDs
and day sections. Back would leave any quality picker, then the programme panel,
then the player. Keep focus on the selected programme when the guide refreshes;
move it only if that row is removed. Show replay and Start Over only when the
provider reports eligibility and the TV session can play the addressed programme.
Verify time zone, retention and programme flags per variant, seekable ranges and
one connection at a time. Do not offer ABR selection for separate provider channels
or silently return a replay to live after a failed switch.

### Letterboxd follow-up

From `e69bd053`, reuse the Foundation parser and matcher before considering any
presentation. Keep member settings off by default and scoped by server, account
and profile. Query public member RSS only while the optional detail/discovery
surface is visible, after ordinary title loads. Keep the 24-member limit, bounded
concurrency and shared 30-minute cache. Test profile switching, cancellation,
duplicate titles, and disabled mode issuing zero requests. Only then consider
a Watch discovery shelf and movie-detail ratings/reviews.

## Focus and performance

- The Build 104 top menu, dropdown policy, signed-out flow, watchdog, Live TV
  browse planner and guide are not replaced. In the Rooms branch of the shell
  the menu offers four roots, so Standard's Movies/Series dropdown is not in
  the Rooms focus graph. A later unaccepted recovery branch has a Standard
  cascade layout jitter fix (`2cd8288d`); it was not merged into the comparison
  layout. Repeat the known dropdown delays and library Back case in Standard.
- Room re-entry remembers one card identity per room. Library identities are
  based on ID and optional media scope, not artwork or ordering. A missing
  card falls back to the first visible destination. Detail return and Settings
  use stack depth/entry tokens, not a direction command or interval timer.
  Existing grid and player focus code remains authoritative within those screens.
- Pushed pages mount only on demand. Room landing cards use symbols, not per-card
  image requests. Large media shelves still use the native lazy rows, artwork
  sizing and caches. Rooms doesn't create another catalog, a second subscription
  to playback progress, or a background refresh loop. The active audio tile
  reads only session existence. These are code-level observations, not device
  frame-rate, memory, or network measurements.

## Before an isolated install

- Keep stable `com.cubbiestream.kyro.tvos` and its
  `com.cubbiestream.kyro.tvos.topshelf` extension untouched. Use a distinct main and
  extension identifier (proposed: `com.cubbiestream.kyro.tvos.rooms` and its
  `.topshelf` child), display name, icon badge and distribution identity.
- Give the proposed app and its extension a dedicated App Group and keychain
  namespace. Audit both entitlements, the Info.plist keychain metadata, app
  container settings, current Apple TV user pairing, and Top Shelf reads.
  Do not inherit stable `group.com.cubbiestream.kyro` or the shared keychain group.
- Give experimental Top Shelf and external links a unique URL scheme instead
  of registering a second owner for `kyro://`. Check pairing/casting discovery
  distinguishes the two apps; don't copy passwords or provider catalogs.
- Keep caches, provider IDs, SQLite/EPG files, favorites and preference stores
  in the experimental containers. Use a separate distribution catalog entry.
  Same Silo account/profile still deliberately means shared **server-side** history
  and personal state; use a test profile when checking isolation.
- This branch changes none of those identifiers. Install coexistence, signing,
  IPA creation, and distribution need separate authorization and verification.

## Physical Apple TV acceptance

Use the same profile, libraries, provider and test media in both layouts.
Record device model, tvOS version and source commit. Test clickpad presses
and touch swipes, not one alone.

1. Switch Standard → Rooms → Standard. Confirm Search, Settings, pairing,
   provider configuration, channel favorites, saved titles and playback progress
   survive. Exit Settings from Watch or Live in Rooms without returning to Home.
2. Walk all four roots, Search, Settings and profile in both directions. Focus
   alone must not change room. Check Down into each room, Up back to its selected
   top-menu item, and two-dimensional navigation through short/long shelves.
3. Open the far end of a long shelf; return through multiple pushes. Check the
   same card and scroll region are restored on Back and room re-entry, including
   after artwork resolves or provider/library data refreshes. Repeat with a long
   title and with the remembered target removed. Toggle Reduce Motion and use VoiceOver.
4. From Watch, choose multiple Silo libraries, including one mixed and one
   custom-named library. Test Recommended, Browse, Collections, collection drill-in,
   Favorites, Watchlist, For You, Calendar and capability-gated Requests.
5. From Home resume a movie and a series episode. Verify Play, pause, ordinary
   VOD seeking, audio/subtitle/version controls, player Back, and exact title/card return.
6. From Live test no-provider setup, categories, favorites, channel search,
   guide filters, date/channel navigation, programme details, tune and return.
   Open and dismiss existing playback menus repeatedly. Confirm the guide does
   not expose unverified archive controls. In Sports, select filters and an
   upcoming date, open and close a game, and try a matched live event.
7. From Listen start an audiobook, change chapters, leave the player, reopen
   Now Playing, and return to the audiobook shelf. Confirm no phantom source,
   Radio, Podcast, or Letterboxd surface appears.
8. Use Instruments or existing diagnostics on the device: compare room switch,
   first paint, rapid shelf moves, memory after repeated round trips, and request
   counts to Standard on the same account. Log any focus move without remote input.

## Host validation

- `bash scripts/run-tvos-rooms-host-checks.sh`: 20 passed. These check room
  order, remembered identities, empty/removed targets, stale ownership
  handoffs and utility focus eligibility. They do not drive a remote or play media.
- ShellCheck, tvOS-target Swift syntax parsing, XcodeGen and `git diff --check`
  passed. The preview rendered on desktop and adapted to the mobile thread.
- **Generic tvOS Release build succeeded** (Xcode 27.1, `SiloTV`, `-jobs 2`,
  `-O -whole-module-optimization`, signing disabled). The output is arm64,
  minimum tvOS 26.0, bundle `com.cubbiestream.kyro.tvos`. Warnings were in
  unchanged HDR API, Sports Sendable and library layout code, plus App Intents
  metadata extraction. No simulator, install, archive, IPA or upload to a
  distribution catalog.

```sh
cd iosApp
xcodegen generate
xcodebuild -project Silo.xcodeproj -scheme SiloTV -configuration Release \
  -destination 'generic/platform=tvOS' -jobs 2 -disableAutomaticPackageResolution \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

The compiled Rooms code is commit `1026e4b32126d32b81d58fd944646a83a18af9c2`.
No physical Apple TV or XCTest UI run was performed. The device checklist is
the acceptance gate, not a record of passes.
