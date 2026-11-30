# Music Choice OCR prototype: stopped at accuracy gate

## Outcome

Same-session bounded video decoding works on the tested audio-only engine session, alongside decoded PCM. Reliable local metadata extraction did **not** pass acceptance. A known album was read incorrectly after H.264 re-encoding, even when multiple Vision passes agreed. Repeating that reading on two frames could incorrectly confirm it for history.

Following the owner's stop condition, development stopped rather than expanding recognition research. The app-facing settings, player/mini-player, history/statistics and system-metadata wiring was removed. Its task-created diff is recoverable in `artifacts/musicchoice-ocr/disabled-integration.diff`. No pre-existing user code or data was reverted. The retained controller is excluded from normal builds behind `KYRO_MUSICCHOICE_OCR_RESEARCH`, with `productionEnabled = false` as an additional gate. There is no production caller. Do not enable this as a song-recognition feature.

The engine experiment is an isolated optional API, not enabled by ordinary playback. The original PCM patch remains byte-identical (SHA-256 `caaf584357dea3d50c62669896276e3b1d5d7da95803c4e1cdb7644855149d0e`). XMPlaylist commit `cfe8b2c4`, the Radio player, iHeartRadio, official logos, programming descriptions, history storage and user preferences remain unchanged.

## Engine implementation

`installMetadataVideoTap()` / `removeMetadataVideoTap()` apply only to the decoded audio-only host on iOS/macOS. The observer borrows packets from the **existing demuxer**, not a new reader or connection. Audio decode, shaping, renderer enqueue and the PCM converter were not changed. No native/software video playback path was changed; no tvOS source was edited or run.

Video parameters are snapshotted before the audio worker starts. An independent utility queue accepts H.264, HEVC or MPEG-2 with an initial size no larger than 1920x1080. Each burst starts at a flagged key packet and feeds subsequent reference packets in order until the first usable image. It uses the existing single-threaded software decoder, then closes it and cools down for 15 seconds. Inter-frame dependencies are not bypassed by sampling arbitrary compressed packets.

Limits: 90 packets / three seconds between decode calls per burst; at most 16 queued packet references / 2 MiB; 512 KiB per packet; one retained output image. Dropped packets invalidate the next admitted group, preserving a contiguous already-queued prefix that may still yield an image. An in-progress decoder call cannot be preempted. Codec changes and unusual timestamps remain limitations, and resolution checks are not a process-memory sandbox. Decoding is never performed on the audio worker, although short admission locks and packet reference cloning add some worker overhead.

Frames carry source PTS, estimated seconds ahead of the audio renderer, monotonic delivery time, burst wall time and packet count. The experimental controller accounts for renderer read-ahead, rejects delayed consumer/OCR work and uses station/generation cancellation. Foreground/background and pause cleanup were designed in the unshipped controller, not demonstrated on an iPhone. The normal app cannot start it.

## Vision/layout experiment

Two Music Choice layouts were investigated:

- A legacy lower-left labeled `Song:`, `Artist:`, `Album:` strip, excluding the right-hand ARTIST FACT panel.
- An upper header containing artist, quoted song title, then album with a parenthesized release year. The DID YOU KNOW panel is outside this metadata region.

The parser checks Music Choice branding, separate MC/logo evidence, normalized field positions, confidence, structured labels/quotes/year and promotional-text exclusions. Fuzzy matching is limited to the stylized logo, never song fields. Vision performs literal and language-corrected passes, with metadata-region passes for disagreements. ROI-relative observation boxes must be mapped back to full-frame coordinates. A monotonic two-frame confirmation interval of 10–40 seconds was prototyped; a missing or changed reading resets it. None of these consistency rules proves semantic accuracy.

## Actual evidence and failures

The sources are public reference images, **not recordings of the owner's current authorized IPTV streams**:

1. [Music Choice design reference](https://www.archivalmatt.com/work-experience/music-choice): correctly extracted *I Believe In A Thing Called Love / The Darkness / Permission To Land*. No year was present. This is a designer's reference, not a live broadcast capture.
2. [Photographed Music Choice Hit List screen](https://www.estatesales.net/IL/Arlington-Heights/60004/1128489): correctly extracted **Titanium / David Guetta / Sia / Nothing But The Beat / 2012** from the original 700x467 photo. Its trivia panel was not mistaken for metadata.
3. [Photographed Pop Country screen](https://www.pinterest.com/pin/chris-young--545639311087725363/): an early full-image pass returned **y'm Comin' Over** rather than **I'm Comin' Over** with reported confidence 1.0. Region-based passes could recover the correct title, album and 2015 year, but the final stricter cross-pass check rejected inconsistent readings. This is a failure/refusal, not a successful accepted extraction.
4. A local H.264/PCM transport fixture was created with native AVFoundation from the Hit List photo and a **separate known Kevin MacLeod PCM recording**. It is not a recording of Music Choice audio/video, and no correspondence between its picture and music is claimed. The actual engine frame tap delivered decoded frames. After this re-encoding, Vision accepted **Noting But The Beat**, while the visible/known album is **Nothing But The Beat**. Multiple passes agreeing did not prevent the error. The ground-truth acceptance assertion failed; it was not relabeled as a pass.

This is the concrete blocker: low-resolution text, stylized fonts, camera perspective and codec resampling can produce plausible, high-confidence, repeatable wrong strings. Brand/layout/trivia filtering addresses provenance but not glyph ambiguity. Without a current authorized broadcast sample showing robust results, automatically recording these readings would not meet the history/statistics requirement. No further recognition technique, external catalog, paid service or signing workaround was investigated.

## Measurements and validation

Focused engine validation passed **39 XCTest checks and two Swift Testing tests**, including public API documentation, PCM tap/converter/pacing/selection checks, unsupported/oversize video rejection and the real audio-only session probe. A first test build hit the SDK's missing `_Testing_CoreImage` overlay; the test switched to the supported VideoToolbox pixel-buffer conversion API. The final selected engine run passed with the intended source.

The constructed transport test produced two stills (source PTS 0 and 22.5 seconds), each after three video packets, alongside **1,128,000 mono 48 kHz PCM samples**, peak 0.68769. PCM is mirrored renderer input and reads ahead, so sample duration is not elapsed heard-audio time. Recorded frame lead was 0 and approximately 6.923 seconds.

Test-process measurements: 16.060 seconds wall time, 0.972 seconds process CPU, peak RSS **152,469,504 bytes**. These include the engine/test runtime and PNG evidence conversion, are not incremental video-only costs, and are not iPhone measurements. Burst wall times were approximately 108 and 518 ms, including waiting between source packets; they are not pure decode CPU times. Vision photo checks measured approximately 0.21 seconds for the original Hit List photo, 0.39 seconds for the rejected Pop Country photo, 0.30 seconds for the wrongly accepted decoded frame, and 0.94 seconds for the large design reference in the recorded failing run. They are host observations, not battery/thermal claims.

Before the final acceptance failure, XMPlaylist's 58 checks and Build 159's 122 checks passed. Subsequent accuracy validation failed and stopped the pipeline. The requested new generic iOS Release compilation was **not run after that failure**. The prior combined Build 160 Release result is not evidence for this new engine experiment. ShellCheck and syntax/diff checks pass; they do not override the failed accuracy gate. Background/locked-screen support, current Music Choice layouts, HEVC/MPEG-2 live streams, phone CPU/memory/thermal/battery, Bluetooth and sustained audio continuity remain unverified for this prototype.

## Reproducibility and rollback

Evidence is retained locally under `artifacts/musicchoice-ocr/`: source photos, the local fixture and its native generator, decoded PNG, `engine-validation.log`, the failing `vision-verified.log`, and the disabled integration diff. The source images/PR evidence are not committed. `scripts/run-musicchoice-ocr-host-checks.sh <image paths>` is an accuracy probe; the supplied decoded-photo fixture is a known failing acceptance input, not a green test suite.

The original PCM patch is untouched. The new video patch is separately retained as `Packages/Patches/aether-musicchoice-video.patch`; materialization verifies the exact stacked tree using a temporary Git index rather than overwriting a modified checkout. The local engine experiment commit is `35badfd`. Reverting the parent OCR experiment commit removes its patch/helper changes; regeneration then expects the original PCM-only checkout, so move the separately modified engine checkout aside rather than overwrite it. The parent helper continues to refuse unexpected worktree contents.

**Readiness: not ready as a reliable metadata feature or for packaging.** The same-session frame mechanism is demonstrated, but the accuracy/history gate failed. The prototype is retained disabled for review. Version/build remain 1.0.160 / 160. No IPA, publication, simulator, production Oracle operation, paid API or tvOS change was made. Android, Roku and Web are outside this isolated Apple Vision/audio-host experiment; no PR or parity issue was opened.

## Hybrid catalog evaluation

The host probe lets the branded Vision passes produce candidates rather than rejecting every disagreement. The iTunes matcher requires strong title and full artist credit, including any featured credit. It permits one character edit in a primary field only when the other primary field is exact and the album independently supports the result. It keeps edition markers significant, rejects ties between distinct releases, and omits artwork when equivalent results disagree. A store track date is not treated as an album year. The probe caches responses for the run and spaces requests four seconds apart; no catalog request is wired to playback.

Run from the repository root:

```sh
bash scripts/run-musicchoice-ocr-host-checks.sh --catalog \
  artifacts/musicchoice-ocr/design-reference.jpg \
  artifacts/musicchoice-ocr/broadcast-chris-young.jpg \
  artifacts/musicchoice-ocr/broadcast-titanium.jpg \
  artifacts/musicchoice-ocr/decoded-frame.png
```

The live US iTunes Search probe passed the policy checks but matched **3 of 4** saved fixtures, representing two of three distinct songs. It recovered Chris Young's title despite the conflicting Vision pass and corrected the re-encoded Titanium album. It refused The Darkness: the catalog returned bonus-track, anniversary and compilation releases rather than an unambiguous exact album. The refused frame was correctly read by Vision, so this is a catalog coverage/edition problem, not another OCR error. No wrong match was accepted in this set. The two Titanium frames are from the same photographed screen; the set is not representative of current authorized IPTV broadcasts. A bounded MusicBrainz recording-search probe returned HTTP 503, so no MusicBrainz accuracy or availability claims are made.

On the Mac, Vision took 349–1,305 ms per fixture and catalog matching 1.29–3.87 ms. The full probe made four catalog requests and took 18.84 s wall time (including rate-limit waits), 2.45 s process CPU, and 125,108,224 bytes peak RSS. These are whole-probe measurements, not incremental overhead or iPhone resource measurements.

The fixture gate failed. The feature remains disabled: no player, mini-player, system metadata, listening history, or statistics integration changed, and no engine or generic iOS Release build was run after this failed gate. The earlier engine and app validation above is historical, not validation of a shipping hybrid feature.
