# Discord announcement draft — approval required

Do not post this until physical-device testing and presentation approval are complete. Replace the download placeholder after the Public Build 164 artifact is verified and a public release asset is approved.

---

Hey folks! I’ve been working on **Kyro X**, an independent native iOS client for connecting to a Silo Server you control, and I’m getting its first community beta ready for `#open-source-projects`.

**iOS Public Beta 1 candidate:** version **1.0.164 (Build 164)**.

What’s in this iOS beta:
- Connect to your own Silo Server, sign in, and choose a profile
- Movies and TV series browsing, search, details, and playback
- Radio with background playback controls and listening history
- Live TV, EPG, and Sports Hub when your server and providers expose them (server-dependent)

**tvOS** is still in development and is not part of this announcement.

The IPA is **unsigned**, so you’ll need to sign and install it with an iOS sideloading method you trust. **iOS 18 or later** is required. After install, open Kyro X and enter the address of your own reachable Silo Server. Kyro X does **not** include media, playlists, provider credentials, a server, or an account.

Download (after approval): _link TBD_

This is a community beta with no guaranteed support response or release schedule. Kyro X is an **independent community project**, not an official Silo product. Feedback and bug reports are welcome via GitHub Issues.

---

## Maintainer notes (not for Discord)

- Candidate branch: `kyro/public-release-164`
- Public scheme excludes Northside / personal-only integrations
- Screenshots: capture on a physical iPhone from the Public Build 164 candidate; sanitize server URLs, accounts, and private media metadata before publishing
- Existing GitHub pre-release `kyro-ios-v1.0.164-build164-rc1` still mentions Nullsign/Feather in body text; refresh that language before pointing the community at it, or publish a separate Public Beta presentation asset
