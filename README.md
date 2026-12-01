# Kyro X

<p align="center"><strong>Independent media for your Apple devices.</strong></p>

Kyro X is an independent native client for iOS and tvOS with Silo Server integration. Connect to a Silo Server you control to browse and play your own media. The app does not include media, playlists, subscriptions, or provider credentials.

> **Community beta:** iOS is available as an unsigned sideloadable IPA. tvOS remains in development. Kyro X is not an official Silo product and is not endorsed by Silo Server maintainers.

## iOS beta download

The latest documented physically accepted iOS release is Build 157. Its published acceptance record reports iPhone 16 Plus testing and 18 checks passed. [Download the current Build 157 IPA](https://github.com/jmargocubs/Kyro/releases/download/kyro-ios-v1.0.157-build157-rc1/Kyro-iOS-v1.0.157-Build157-Unsigned.ipa) · [Release details and checksum](https://github.com/jmargocubs/Kyro/releases/tag/kyro-ios-v1.0.157-build157-rc1).

The IPA is unsigned. You must use a sideloading method and signing identity of your choice; this is not an App Store or TestFlight install. iOS 18 or later is required. Release baseline is under review; see [Known limitations](docs/known-limitations.md).

## Feature status

### Documented in the current iOS beta

- Silo Server connection, sign-in, profile selection, and library browsing.
- Movie and TV series browsing, search, details, and playback.
- Radio stations, discovery, background playback controls, listening history and statistics.
- Personalization and settings backup.

### Experimental / server-dependent

- Live TV, electronic program guide (EPG), and Sports Hub. Availability and behavior depend on server configuration; these areas are not covered by Build 157's published acceptance checklist.
- Playback varies by media format, network, and server configuration.

### Planned

No public roadmap or release schedule is promised. Feature proposals are welcome, but are not commitments.

## Install and connect

1. Confirm your device runs iOS 18 or later and obtain the IPA from the release link above.
2. Choose a reputable iOS sideloading tool and follow its current instructions to sign and install the unsigned IPA with an Apple account/developer signing identity. Signing validity and refresh requirements depend on your signing method.
3. Open Kyro X and enter the address of your own reachable Silo Server.
4. Sign in with your server account, select a profile if prompted, then browse services enabled for that account.

Kyro X does not provide a server or account. Never post passwords, tokens, server addresses, playlist URLs, or private media details in public reports.

## Screenshots

Screenshots will be added after current-build captures have been taken and privacy-reviewed. No mockups or unverified older screenshots are presented as current release evidence.

## Community

- [Report a bug](https://github.com/jmargocubs/Kyro/issues/new?template=bug-report.yml)
- [Request a feature](https://github.com/jmargocubs/Kyro/issues/new?template=feature-request.yml)
- Read [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md).

This is a volunteer community project. There is no guaranteed support response or release schedule.

## License and acknowledgments

Source is licensed under AGPL-3.0-or-later with additional permissions described in [LICENSE](LICENSE), [APPSTORE-EXCEPTION.md](APPSTORE-EXCEPTION.md), and [PLATFORM-EXCEPTION.md](PLATFORM-EXCEPTION.md). Silo marks remain subject to [TRADEMARK.md](TRADEMARK.md). Required upstream and third-party notices, including AetherEngine attribution, are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
