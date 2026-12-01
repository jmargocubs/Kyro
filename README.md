# Kyro X

<p align="center"><strong>Independent media for your Apple devices.</strong></p>

Kyro X is an independent native client for iOS and tvOS with Silo Server integration. Connect to a Silo Server you control to browse and play your own media. The app does not include media, playlists, subscriptions, or provider credentials.

> **Public Beta 1 candidate:** iOS version **1.0.163 (Build 163)** has been packaged as an unsigned IPA. Physical-device testing and final presentation approval remain pending; this is not yet a public release. tvOS remains in development. Kyro X is an independent community project, not an official Silo product.

## iOS Public Beta 1

**Candidate: version 1.0.163 (Build 163).** This privacy-cleaned candidate preserves the approved Build 162 application functionality and separates Personal-only integrations from the Public build. The unsigned IPA has passed archive-integrity and binary marker checks; physical-device testing and final release approval are still pending. No public release asset is available yet.

When released, the IPA will be unsigned and users will need to sign and install it using an iOS sideloading method of their choice. It is not an App Store install. iOS 18 or later is required.

## Feature status

### Implemented in the iOS candidate

- Silo Server connection, sign-in, profile selection, and library browsing.
- Movie and TV series browsing, search, details, and playback.
- Radio stations, discovery, background playback controls, listening history and statistics.
- Personalization and settings backup.

### Experimental / server-dependent

- Live TV, electronic program guide (EPG), and Sports Hub. Availability and behavior depend on server configuration; verify with your own Silo Server and provider setup.
- Playback varies by media format, network, and server configuration.

### Planned

No public roadmap or release schedule is promised. Feature proposals are welcome, but are not commitments.

## Install and connect

1. Confirm your device runs iOS 18 or later. A public download will be linked here after device testing and release approval.
2. Choose a reputable iOS sideloading tool and follow its current instructions to sign and install the unsigned IPA with an Apple account/developer signing identity. Signing validity and refresh requirements depend on your signing method.
3. Open Kyro X and enter the address of your own reachable Silo Server.
4. Sign in with your server account, select a profile if prompted, then browse services enabled for that account.

Kyro X does not provide a server or account. Never post passwords, tokens, server addresses, playlist URLs, or private media details in public reports.

## Screenshots

The gallery will use genuine Build 163 iPhone captures only. Screenshots are omitted until the physical-device captures have been reviewed for private server names, account details, provider URLs, and personal media metadata. See [`docs/screenshots/README.md`](docs/screenshots/README.md) for the gallery plan and capture checklist.

## Community

- [Report a bug](https://github.com/jmargocubs/Kyro/issues/new?template=bug-report.yml)
- [Request a feature](https://github.com/jmargocubs/Kyro/issues/new?template=feature-request.yml)
- Read [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md).

This is a volunteer community project. There is no guaranteed support response or release schedule.

## License and acknowledgments

Source is licensed under AGPL-3.0-or-later with additional permissions described in [LICENSE](LICENSE), [APPSTORE-EXCEPTION.md](APPSTORE-EXCEPTION.md), and [PLATFORM-EXCEPTION.md](PLATFORM-EXCEPTION.md). Silo marks remain subject to [TRADEMARK.md](TRADEMARK.md). Required upstream and third-party notices, including AetherEngine attribution, are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
