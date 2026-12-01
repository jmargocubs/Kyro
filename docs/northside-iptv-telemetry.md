# Optional Northside IPTV monitoring

Sharing is **off by default**. On iOS, open Live TV settings. On Apple TV, open
Live TV Providers → Northside IPTV telemetry. Enter the **write-only Northside
ingestion credential**, turn sharing on, save, and start a new tune. IPTV
playback does not require Northside setup. The credential is stored in the
app-local Keychain and is never included in an event body or settings backup.
Disable sharing to stop new uploads, or use **Disable and Clear** to remove the
credential too. A request already sent cannot be recalled.

## Reporting

A tune or explicit Retry starts a new random session. A channel switch ends
the old session and starts another. Stop, stream end and terminal failure close
the session. Heartbeats run every 60 seconds while the app can execute, with
an extra update on first playing motion. Viewing time counts intervals the
controller reports playing. Kyro cannot observe transitions while suspended.

Reports include channel name, a hashed local channel ID, resident current and
next EPG listings, generic device/platform labels, and the app version. They
exclude stream and artwork URLs, provider credentials, account/profile IDs,
and EPG summaries.

Startup is **tune to first playing motion**, not the first presented frame.
Reconnects are **controller retunes**, not internal AetherEngine retries.
Metrics come from the existing engine: resolution, codecs, observed or
source-nominal FPS, bitrate, buffer health and, when available, dropped-frame
counts for the current load. Native remote HLS variant bandwidth is
**declared**, while measured bitrate samples the media played. Loopback
player-link throughput is omitted, not reported as provider throughput.

## Delivery and playback isolation

Kyro POSTs to the existing `/v1/iptv/sessions/{start,heartbeat,end}` endpoints
at the fixed Northside HTTPS origin without following redirects. The transport
runs separately with one in-flight request, a five-second resource timeout,
and an in-memory queue capped at 64. It coalesces pending updates per session,
backs off on failure, and can retry when another event arrives. Stale live
updates are discarded. The queue is not persisted; Northside expires
unattended sessions after 180 seconds.

The sender does not open a media stream or fetch guide data. It reads the
same engine diagnostics and resident guide cache. Playback, PiP and background
policies do not wait for Northside or use its response.

## Verification

Run `bash scripts/run-northside-host-checks.sh` for lifecycle and outage checks.
Add `--wire` to generate events for Northside's `KYRO_TELEMETRY_EVENTS` loopback
test at `26f4902f8d4f8b38e5e3ea88f6e6a4184e20ad9d`. This needs no real
credential, stream, or VPS access.

On iPhone 16 Plus and Apple TV, confirm default-off viewing, settings/Siri
Remote focus, Keychain persistence, authenticated reporting over the Tailnet,
switching and stopping, two devices within provider limits, outage/recovery
and disabling mid-playback. On iPhone, also verify PiP and background/foreground.
Compare provider connection counts with sharing off and on, and measure app
CPU, memory and playback pacing during repeated channel switches. Dashboard
Kyro sessions and Xtream provider counts are independent.

This is a Kyro-only integration. The Northside contract is unchanged. No
changes are needed in Silo server, Web, Android or Roku.
