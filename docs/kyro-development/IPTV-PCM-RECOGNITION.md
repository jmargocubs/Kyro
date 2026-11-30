# IPTV song recognition: expose PCM from the active stream

This follow-up keeps **1.0.160 (160)** and starts from `6a1365c1`. It does not package or install an IPA.

## Cause and correction

Kyro already requests AetherEngine's decoded audio-only route (`audioOnly: true`, `preferredDecodePath: .software`). At the pinned upstream revision, `AudioPlaybackHost` reads the selected audio packet with libavformat; `AudioDecoder` decodes it with libavcodec and produces interleaved Float32 `CMSampleBuffer`s. The host enqueues those buffers into `AVSampleBufferAudioRenderer`. Its sibling `SoftwarePlaybackHost`, used for software **video** playback, already mirrors that kind of buffer to `AudioTapPCMConverter`. Both decoded and AVPlayer-managed audio-only sessions have backend `.audio`, but the old tap dispatch handled neither. This was a missing connection inside AetherEngine, not missing PCM from the provider.

The patch selects the existing tap API only when the decoded audio-only host is present. It mirrors accepted renderer input with a utility-queue converter and at most 32 in-flight input buffers. It coalesces small codec frames into 100 ms chunks, like the native tap, so bursts do not prematurely fill the existing bounded stream queue. The playback worker never waits for conversion or for the consumer. The same mono Float32 48 kHz format and source timestamps reach Kyro; renderer enqueueing, rate, audio-session ownership, and channel layout do not change. The audio-only AVPlayer route and video route selection are unchanged. The new route is enabled on iOS and for macOS verification, not tvOS.

Kyro uses one continuous PCM interval for each Shazam signature, restarting the interval on discontinuity instead of joining audio across bursts, reconnects or seeks. Its existing optional setting, station-generation cancellation, verified source precedence and second-match requirement for history and statistics remain intact. There is no microphone or additional origin request. Playback with Identify Songs off does not start conversion. With it on, capture is capped at exactly 10 seconds of PCM per window (18 seconds wall time), with the existing backoff. These are work limits, not battery measurements.

The tap reuses the playback decode and adds one mono conversion and copy during each active window (48,000 Float32 samples, about 192 kB per second of captured audio). With a steady 75-second confirmation interval, each 10-second window covers about 13% of audio time. The existing 256-chunk consumer queue sheds excess output and bounds retention; it is not a second stream cache. Full video decoding plus OCR would add more work while the Radio UI is visible. No iPhone battery or thermal comparison has been measured.

The first real ShazamKit probe exposed a second blocker: accumulating whole buffers until the old 12-second target produced a 12.1-second signature. ShazamKit returned `com.apple.ShazamKit 201` (invalid signature duration). The runtime limits were 1–12 seconds for the custom catalog and 3–12 for Shazam's catalog. The accumulator now counts frames and trims the final buffer to leave two seconds of headroom.

## Measured evidence

- On macOS, Aether's actual `.audio` backend, using the decoded host, produced audible PCM from [*Local Forecast - Elevator* by Kevin MacLeod](https://incompetech.com/music/royalty-free/mp3-royaltyfree/Local%20Forecast%20-%20Elevator.mp3). An AAC encode of the recording reached the renderer at stereo 44.1 kHz. The tap delivered a continuous **14.10 seconds** after renderer priming, mono 48 kHz Float32, peak **0.6877**.
- A bounded probe of WNIJ's public live MP3 stream forced the same decoded audio-only route. Delivering individual codec frames initially filled the consumer queue. After grouping those frames, the probe captured **12.00 continuous seconds** in 120 buffers, peak **0.8751**, with only the initial discontinuity. This is a real HTTP stream check of the engine path, not a Music Choice, SiriusXM, or iHeart app playback test.
- The app's signature accumulator consumed that tap output. Real ShazamKit matched its **10.0-second** signature against a local custom catalog built separately from the original MP3. The app's metadata mapper returned **Local Forecast - Elevator / Kevin MacLeod**, source `.recognized`. This proves the decode, tap, fingerprint and song/artist mapping, not iPhone UI adoption or the separate history-confirmation window.
- A request for the same valid signature to the public Shazam catalog from the standalone Mac probe failed: **`com.apple.ShazamCore 102`**, underlying **`AMSErrorDomain 306`**. No public-catalog match was observed. The returned codes did not establish whether Feather would authorize Kyro, and the standalone Mac process is not a test of the app's provisioning.
- The four focused Aether tap suites passed **27 tests**. Application host checks passed: Build 129 **66**, Build 155 **136**, Build 157 **50**, Build 159 **122**. The pin-and-patch script was exercised on a fresh checkout and accepted the identical materialized tree on a second run.

To repeat the known-recording check with a local authorized audio file:

```sh
bash scripts/prepare-aether-audio-engine.sh
swift run --package-path Packages/AetherEngine -j 2 aetherctl audiotap \
  --audio-only --duration 14 --out /path/to/tap.wav /path/to/source.m4a
bash scripts/run-kyro-iptv-recognition-check.sh /path/to/original.mp3 /path/to/tap.wav
```

The host check expects the named test recording and the engine's float WAV. Its optional `--apple` makes one public-catalog request; the custom-catalog check does not require that request.

## Why not switch routes or OCR in Radio?

- The current route does not decode video at all. Aether's `makeFrameExtractor()` opens an independent demuxer even when it shares the starve/yield signal. It cannot be the source of Radio's frames without another connection.
- On a **native Live TV** video session, Aether exposes `nativePlayerLayer`; the current `AVPlayerItem` can host an `AVPlayerItemVideoOutput` alongside playback. A foreground Live TV proof would sample only on demand and feed a cropped image to `VNRecognizeTextRequest`, requiring stable placement and repeated results. That does not cover software video routes, which do not expose a public live pixel-buffer output. Radio would have to carry a video route to use it. Aether drops software video decoding in background-audio mode, and no native frame access under screen lock was established. An OCR prototype on an unrelated still would not test Music Choice. No product OCR prototype or video-route change was made.
- Aether's native remote-HLS audio tap can separately fetch and decode segments. It is not safe to substitute for the current one-connection IPTV path. Forcing software **video** solely to get the old tap would add a video pipeline and change playback and background behavior. The renderer-input patch needs neither.

## Authorization and alternatives

Apple distinguishes [custom catalogs from the Shazam music catalog](https://developer.apple.com/shazamkit/). Apple lists ShazamKit under [App Services](https://developer.apple.com/help/account/services/shazamkit); success in a local custom catalog is not proof of Shazam service authorization on a Feather installation. No signing settings or provisioning materials were changed.

A local custom catalog can match offline, but only against lawfully supplied, maintained reference recordings. It is not a reliable replacement for identifying arbitrary broadcasts. [AcoustID](https://acoustid.org/webservice) requires an application key and restricts the free service to noncommercial use; short live-broadcast coverage was not established. Chromaprint alone does not return titles or artists. Commercial API services were not adopted. An authorized provider metadata feed would be cheaper on-device than audio recognition, but neither the official SiriusXM listings nor XMPlaylist's public site establish permitted API access. No new outside service is required by this patch.

The AcoustID documentation checked on November 29, 2026 also says lookups will require a user key from January 1, 2027. It is not a drop-in, anonymous, zero-setup fallback. No credentials were requested and no subscription or service infrastructure was added.

## Build and rollback

The checked-in patch is separate from Kyro's application changes. `xcodegen generate` runs `scripts/prepare-aether-audio-engine.sh`. It checks out the same upstream revision and applies the exact patch into the ignored `Packages/AetherEngine` directory. It refuses a different or modified directory rather than overwriting it. It does not change the shared SwiftPM checkout. The Xcode project uses that local package, not the original unpatched URL package, so the normal generate-and-build workflow includes the change. To undo it, revert the integration commit and regenerate; the separately tracked engine patch can then be reverted independently. No dependency upgrade or tvOS source edit is part of this change.

This is specific to Kyro's optional iOS recognizer and its Aether transport. No Silo API, Android, Roku or Web client behavior changes.

## Retained verification evidence

The host probe and regression logs are retained locally under `artifacts/iptv-recognition/` (ignored, not committed). `aac.log`, `live.log`, `local-catalog.log`, `engine-tests.log` and `host129.log` / `host155.log` / `host157.log` / `host159.log` record the checks above. These are host results, not device playback acceptance.

The provider interruption left an orphaned compiler and no terminal Release result. Continuation stopped only that task's compiler and started a tracked incremental Release build, without cleaning DerivedData. Xcode's package resolution had also removed the old shared Aether checkout; the investigation checkout's Git objects were recovered from the exact upstream pin, and its stale alternate-object pointer was removed. The engine source remained byte-identical to the retained patch. The removed pointer contained only the old DerivedData object-directory path and can be reconstructed, but is no longer needed.

The tracked command completed with **exit code 0** on November 29 at 21:02 CST:

```sh
xcodebuild -quiet -project iosApp/Silo.xcodeproj -scheme Silo \
  -configuration Release -destination 'generic/platform=iOS' -jobs 2 \
  CODE_SIGNING_ALLOWED=NO build
```

The resulting `Release-iphoneos/Silo.app/Silo` executable was freshly written at 21:02:28, and its Info.plist still reports **1.0.160 / 160**. `nm` confirms `AudioOnlyTapReader` symbols in the linked executable. The log nevertheless contains `error: the following command failed with exit code 0 but produced no further output`, naming `SwiftCompile normal arm64` for AetherEngine, as well as compiler warnings. This is a successful command and fresh linked-output check, not a clean-log claim. No retry, archive, IPA, simulator run, signing change or publication followed. The anomalous Xcode diagnostic remains a validation caveat.

The isolated engine commit is `8cd3c00` in the local engine repository. The parent repository retains the exact reversible patch in `81522ef6`; the application integration follows separately. ShellCheck and `git diff --check` passed. Previously captured focused tests above cover the same unchanged source tree; the continuation did not repeat them merely because the provider changed.

## Physical acceptance

Use a separately approved device build to test both Music Choice and SiriusXM with Identify Songs enabled. Verify sustained PCM, a match from Apple's public catalog, and correct title and artist on Radio. Switch stations mid-window, lock and unlock the phone, change to a Bluetooth route, and confirm that background audio and leveling continue and unconfirmed matches stay out of history and statistics. If the catalog refuses the request, collect the exact device error and verify the signed App ID's ShazamKit service; do not infer it from the Mac error. Also check a normal Live TV video channel, Sports Hub and a podcast for playback regressions.

**Readiness:** the PCM correction and bounded signature path are ready for controlled physical acceptance, subject to the build-log caveat. Reliable Music Choice/SiriusXM recognition is not established, and the combined update is not release-accepted. No Music Choice or SiriusXM device stream, public-catalog success, locked-screen recognition, Bluetooth route change or battery measurement was verified in this investigation.
