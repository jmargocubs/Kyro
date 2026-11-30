# Music Choice screen text (experimental)

## Status

An optional, **experimental**, foreground-only feature reads the song panel on Music Choice video and shows the song only after the Apple iTunes catalog validates its title and artist. It is off by default (Radio Settings → Song Details → "Music Choice Screen Text (Experimental)"). It has **not been tested on an iPhone** and stays labeled experimental until physical-device acceptance.

Version and build stay 1.0.160 / 160. No IPA, publication, simulator run or tvOS change was made.

## How a song is accepted

1. **Frames.** The engine's same-session metadata video tap (`35badfd`, `Packages/Patches/aether-musicchoice-video.patch`) decodes a still from the existing IPTV connection about every 15 seconds. It opens no second connection. PCM delivery and the audio path are unchanged. The tap runs only while Kyro is active; entering the background detaches it.
2. **Vision.** Up to four text-recognition passes (full frame and metadata band, literal and language-corrected) produce candidate readings. A frame needs Music Choice branding and one of two known layouts: the quoted header ("Artist / "Title" / Album (Year)") or the labeled band ("Song: / Artist: / Album:").
3. **Song identity (required).** `KyroMusicChoiceCatalog.identify` compares readings with iTunes Search results:
   - Title and artist must match. One OCR character error is tolerated in a value of 8 or more characters, in only one of the two fields. At least one reading must match both exactly, and at least two readings must support the song.
   - Many catalog entries for the same song (album, deluxe, compilation, single) are **one identity**.
   - Two different songs or artists matching the readings is a refusal (`ambiguousSong`).
   - Edition markers stay significant: "(Live)", "(Remix)" and "(2002 Version)" never match a plain on-screen title.
   - Credit separators are ignored ("Lady Gaga & Bradley Cooper" = "Lady Gaga / Bradley Cooper"). Credit order and missing credits are not.
   - A trailing "!" read as l/I/i/t/1 ("Hey Yal") is treated as the same glyph only when the catalog title has that "!".
4. **Album, year and artwork (optional).** These are kept only when exactly one catalog album name agrees with the on-screen album (edition suffixes such as "(Bonus Track)" and "- Single" are ignored). The catalog spelling corrects OCR errors ("Noting" → "Nothing"). The year comes from the screen, and only when all readings agree; store track dates are not album years. Otherwise album, year and artwork are omitted and the station logo stays. The song is still shown.
5. **History and statistics (stricter).** The song shows after one validated frame. It is recorded in Recently Played Songs and statistics only after a second frame, 10–40 seconds later in stream time, validates the same song identity. A refused, ambiguous or missing frame resets that confirmation. Stream, provider and Shazam metadata stay preferred over screen text.

Catalog requests (`KyroMusicChoiceCatalogSearch`) send only the on-screen artist and title. They are spaced at least 3 s apart with at most 12 a minute (Apple documents about 20), and results are cached per search term for six hours, newest 120. When the budget is spent or the network fails, the frame is deferred, never guessed. Station Info shows the reader's status: waiting, paused, no panel, not in catalog, ambiguous, deferred, identified or confirmed.

## Accuracy

Run from the repository root:

```sh
xcrun swiftc -parse-as-library -O scripts/make-musicchoice-ocr-fixtures.swift -o /tmp/mc-fixtures
/tmp/mc-fixtures artifacts/musicchoice-ocr/synthetic
/tmp/mc-fixtures artifacts/musicchoice-ocr/holdout holdout
a=artifacts/musicchoice-ocr
bash scripts/run-musicchoice-ocr-host-checks.sh --accuracy $a/catalog-cache \
  $a/design-reference.jpg $a/broadcast-chris-young.jpg $a/broadcast-titanium.jpg $a/decoded-frame.png \
  $a/synthetic/manifest.tsv
bash scripts/run-musicchoice-ocr-host-checks.sh --accuracy $a/catalog-cache $a/holdout/manifest.tsv
```

Fixtures:

- **Saved (4):** a Music Choice design reference, two photographs of TV screens, and the Titanium photo re-encoded to H.264 and decoded by AetherEngine. None is a current authorized IPTV capture.
- **Synthetic tuning set (70):** 14 songs (2 fabricated) rendered locally in the two layouts, then degraded five ways: clean 720p; 640×360 JPEG q0.30; 480×270 blur + JPEG; 640×360 H.264 at 250 kbit/s decoded from a non-keyframe with AVFoundation; 720×480 SD squeeze + noise + JPEG q0.35.
- **Hold-out set (40):** 8 different songs (1 fabricated), generated after the matcher rules were final and reported without further tuning.

Synthetic frames use system fonts, not Music Choice's broadcast fonts, artwork or motion.

| Set | Frames (real / fabricated) | Song correct | Song wrong | Real song refused | Fabricated accepted |
| --- | --- | --- | --- | --- | --- |
| Saved | 4 / 0 | 4 | 0 | 0 | 0 |
| Synthetic tuning | 60 / 10 | 55 | 0 | 5 | 0 of 10 |
| Hold-out | 35 / 5 | 35 | 0 | 0 | 0 of 5 |
| **Total** | **99 / 15** | **94 (95%)** | **0** | **5** | **0 of 15** |

All five refusals are "Old Town Road" by Lil Nas X / Billy Ray Cyrus. The only iTunes entries with that credit are titled "(Remix)" while the screen title is not, so refusing is the intended outcome.

Album, year and artwork (only for correctly identified songs):

| | Confirmed correct | Confirmed wrong | Omitted |
| --- | --- | --- | --- |
| Album | 94 | 0 | 0 |
| Year (shown only by the quoted-header layout) | 53 | 0 | 41 (labeled band has no year) |
| Artwork | 94 attached | — | 0 |

Every fixture album also exists in the catalog, so the omission path (album not confirmed → song kept, album/year/artwork omitted) is covered by the offline policy checks, not by a fixture.

The two rules for credit separators and the "!" glyph were added after inspecting the tuning set: "Shallow" and "Hey Ya!" were refused before them. The hold-out set measures the final rules.

## Resource measurements (Mac host, not iPhone)

- Vision (all passes, one frame): median 173 ms and p90 296 ms on the saved + tuning set; median 214 ms and p90 516 ms on the hold-out set; maximum 927 ms (2500×1702 design reference).
- Whole process for 74 frames with catalog responses served from the disk cache: 16.1 s wall time, 18.2 s CPU (user + system), about 0.25 s CPU per frame, 135.5 MB peak RSS.
- Hold-out (40 frames, 9 live iTunes requests at 3.5 s spacing): 31.1 s wall time, 11.9 s CPU, 98.8 MB peak RSS.
- First live run of the tuning set: 21 iTunes requests for 74 frames, because readings are cached per search term.

These figures include the test harness and image decoding. They are not incremental feature costs, and they are not iPhone CPU, memory, thermal or battery measurements.

## Limitations

- No current Music Choice broadcast was tested. Real channels may use other layouts, fonts, animations, tickers or ad slates. An unknown layout yields no song.
- Foreground only. Locked-screen and background operation are not supported, by design.
- The catalog is the US iTunes Search API (or the device region). Songs missing from it, or listed only as remixes or live versions, are refused. MusicBrainz returned HTTP 503 during a bounded probe and is not used.
- Reordered or partial credits are refused.
- A song is identified from a frame up to 10 s old. A song change right after a frame can show the previous song until the next frame (about 15 s), and it cannot reach history without two agreeing frames.
- The toggle is not part of the Settings backup.
- iPhone CPU, battery, thermal effect, Bluetooth and sustained audio continuity with the tap running are unverified.

## Rollback

Turning the toggle off stops the reader and detaches the engine tap. Reverting the integration commit removes the player, settings, Station Info and history wiring; matcher commit `9750e218` and engine commit `35badfd` stand alone. History entries written by this feature keep `metadataSource = provider` with `isVisualMetadata = true`, so builds without the feature can still read them.

Android, Roku and Web are out of scope: this depends on Apple Vision and the Apple-only AetherEngine audio host.
