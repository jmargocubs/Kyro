# Rooms TV distribution

Only a push to `kyro/tvos-rooms` that changes `.github/rooms-tv-release.json`
starts distribution. Increment the experiment's build number there. The hosted
job checks the pushed commit, builds with signing disabled, and rejects the
stable identity before its separate publication job runs. Production workflows
are unchanged.

The catalog repository imports verified public Rooms TV prereleases every six
hours using its own repository-scoped Actions token. The catalog workflow can
also be run manually after a release. Kyro does not write to the catalog and
does not need cross-repository write credentials.

- Application: `com.cubbiestream.kyro.tvos.rooms` (Kyro X Rooms TV)
- Top Shelf: `com.cubbiestream.kyro.tvos.rooms.topshelf`
- Private shared preferences: `group.com.cubbiestream.kyro.tvos.rooms`
- Keychain: signing-team prefix + `com.cubbiestream.kyro.tvos.rooms.shared`
- URL: `kyro-rooms-tv://` (both Top Shelf actions and the application's handler)
- Release: `kyro-tvos-rooms-v<version>-build<build>`
- Catalog identity: the Rooms bundle ID, with its own version history.

The unsigned IPA does not carry effective entitlements. The signing setup
must provision both identifiers and grant both targets the experimental group
and shared keychain access from RoomsTV.entitlements. Its team prefix must
also be applied to both bundles' SiloKeychainAccessGroup Info.plist value.
Do not substitute production groups. A signing setup unable to grant these
capabilities cannot validate shared Top Shelf access.

Standard remains available via Settings. The dedicated bundle gives local
preferences and files a new sandbox; there is no automatic stable migration.
The current Apple TV settings offer no general backup/import flow. Existing
iOS backup behavior and server data are not changed. The same Silo server
profile still shares server-side favorites and playback history by design.
Test both installs together, separate sign-ins, Top Shelf Browse and Play,
and the full Siri Remote and playback checklist before device acceptance.
