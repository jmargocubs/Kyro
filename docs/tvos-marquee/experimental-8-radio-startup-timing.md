# Marquee radio startup timing (SiriusXM vs Music Choice)

Experimental 7 added per-stage startup lines for IPTV radio. Experimental 8 adds the channel
look-up that runs before the engine starts. No build has measured a SiriusXM improvement yet,
and none is claimed. These notes say how to collect evidence on the next physical acceptance run.

## What each line means

All lines are `radio iptv_startup` entries in `kyro-lifecycle.log`. The journal never records
channel names, URLs, or account data.

| Stage | Measures | Distinguishes |
| --- | --- | --- |
| `channel_lookup_finished lookup_ms=` | From choosing the station to the IPTV channel being found in the provider catalog (`resolvePlayback`). | Route lookup in the app, before any connection. |
| `route_lookup_started` | Start of an engine attempt. `tune_ms` and `attempt_ms` start counting here. | Begins engine timing. |
| `engine_load_requested` / `engine_load_returned` | The engine's load call. | Engine loading. |
| `first_playlist_response response_ms= connect_ms= link=` | The first HLS playlist: time to response headers and TCP/TLS connect. `link=local` means the loopback relay. | Provider connection and response. |
| `first_audio_segment_response …` | The first audio segment request. | First audio data arrival. |
| `buffering_entered` / `buffering_left` | Engine buffering transitions. | Buffering. |
| `audio_decoder_reported`, `audio_tracks_detected` | The engine reported an audio decoder or tracks. | Decoder initialization. |
| `transport_fallback`, `compatibility_fallback`, `provider_rejected` | A retry over the relay, the compatibility pipeline, or a provider refusal. | Compatibility fallback. |
| `clock_advancing` / `clock_stalled` | The playback clock moved, or did not move, after `playing`. | Playback clock advancement. |

`clock_advancing` does not prove that audio was audible. Audibility is judged by ear during the
test.

## Collection procedure (needs owner permission for that session)

1. Install the Experimental 8 IPA. Launch Kyro X Marquee and wait until Home finishes loading.
2. For each family, do three cold tunes, 30 seconds apart:
   Radio › SiriusXM channel, then Back. Then Music Choice, then Stingray.
   For each tune, note by ear when audio first becomes audible (a phone stopwatch is enough).
3. Copy the journal. The tvOS app has no export screen, so this is read-only `devicectl` access to
   the paired Apple TV, and it needs the owner's permission for that session:
   `devicectl device copy from --domain-type appDataContainer --domain-identifier com.cubbiestream.kyro.tvos.marquee`
   for `Library/Caches/Diagnostics/kyro-lifecycle.log` (and `kyro-lifecycle.1.log`).
4. Compare per family: `lookup_ms`; `first_playlist_response` `connect_ms`/`response_ms`;
   `first_audio_segment_response` `tune_ms`; `buffering_left` `tune_ms`; `clock_advancing` `tune_ms`;
   and any fallback lines.

## Reading the result

- Large `lookup_ms` for SiriusXM only: the app's catalog look-up is slow. This can be fixed in
  the app.
- Large playlist or segment `response_ms` or `connect_ms` with `link=remote`: the provider or
  network is slow. Kyro cannot remove that time without parallel connections, which are not
  allowed.
- A `transport_fallback` or `compatibility_fallback` before audio: the first attempt failed, and
  that time is lost before the retry.
- A long gap between `first_audio_segment_response` and `clock_advancing`: buffering or decoder
  start. Only change buffer targets if the journal shows this gap.
