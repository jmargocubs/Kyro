# Apple TV Rooms — design and baseline

Rooms is an opt-in tvOS layout over the accepted Build 104 app. It groups existing
destinations without replacing their playback, library, profile or provider services.

## Baseline and references

- Start: [Build 104 release](https://github.com/jmargocubs/Kyro/releases/tag/kyro-tvos-v1.0.104-build104-rc1),
  source `f66d9e929cce41c90b67bbeaffaf057f342438d1`. Both the remote RC tag and
  the peeled stable tag resolve to that commit. The release text predates hardware testing;
  acceptance is recorded in `e38c06b0` and the annotated stable tag. The record covers
  navigation, Live TV toolbar, Movies, Series, Sports, Search and Settings. The Movies/Series
  dropdown and Live TV category handoff had accepted residual issues.
- The [Build 105 release](https://github.com/jmargocubs/Kyro/releases/tag/kyro-tvos-v1.0.105-build105-rc1)
  explicitly says it is not an approved update. Labs 105/106 were separate experiments.
  Later local development and telemetry commits are not an acceptance record. The
  [distribution catalog](https://jmargocubs.github.io/feather-apps/source.json) still lists 104 for tvOS.
- iOS references read from Git objects: `42f9cd1d` (prototype, visual comparisons,
  Rooms implementation report and feature inventory), Build 166 (`bae402da`), and
  Letterboxd (`e69bd053`). No active worktree contents are needed.

## Navigation choice

Keep the existing TV top menu and a single stack. Replace the long row of roots with
Home, Watch, Live and Listen in Rooms. Preserve Search, Settings and profile access.
Select enters a room or card; focus alone doesn't switch rooms. There is no sidebar.
Directional movement stays with tvOS. Room cards push existing destinations, so Back
first unwinds the current page rather than changing rooms. The extra Select from a
room is intentional: there is no new dwell flyout competing with swipes.

A system tab bar would change the accepted focus geometry and affect the existing
content and player contracts. A sidebar would claim the same Left gesture used to
move through shelves and grids. Inline segmented sections are viable later, after
the existing entry and Back paths have been verified with the physical remote.

Use the iPhone prototype's structure, not its dimensions: wide shelves, clear white
focus states, burgundy depth, restrained crimson and no permanent secondary chrome.
Keep Home's existing cinematic marquee and server shelf order. In Watch, keep each
library and its sections intact. Live groups the existing TV guide and Sports Hub;
Listen exposes only audio routes actually supported on tvOS.

## Risk gates

- Exercise swipes as well as clickpad presses. Test exact focus return from details,
  Settings, guide, and playback. Repeat while shelves or schedules refresh.
- Don't add catch-up controls until both the provider and TV player are proven on
  Apple TV, including seek semantics and switching between provider channel variants.
- Don't port iOS Radio/Podcasts UI or Letterboxd networking in the shell change.
- No app identity, authentication, sync, provider schema or media engine changes.
- Android, Roku and Web: not affected. This is an opt-in Apple TV shell over existing
  APIs; no API contract, playback semantics or shared user data changes.
