# Kyro X Personal and Public builds

Kyro X uses one source tree and two iOS build configurations. **Public** is the
default for community distribution. **Personal** keeps the optional Northside
monitoring integration for local development.

## Public build

The `Kyro X Public` scheme compiles with `KYRO_PUBLIC_BUILD`. Northside
telemetry and its settings view are excluded, and the app has no telemetry
origin in its Info.plist. Public packaging checks the IPA's build-variant
marker, scans archive contents for private integration markers, scans reachable
source history for private telemetry endpoints, and runs Gitleaks before
release or catalog upload.

Use `scripts/package-ios-public.sh` for a local unsigned Build 163 package.
The script refuses to start while another `xcodebuild` process is active. It
uses a dedicated output/DerivedData location under `build/public-ios-unsigned`
and writes the final ignored artifact under `iosApp/artifacts/public/`.

## Personal build

Create the ignored local configuration from the safe example:

```sh
cp iosApp/Signing/Personal.local.xcconfig.sample \
  iosApp/Signing/Personal.local.xcconfig
```

Set `NORTHSIDE_TELEMETRY_ORIGIN` in that local file to the private HTTPS
endpoint used by the Personal app. Do not commit the local file or put a token
in it. Enter the separate write-only telemetry token in the Personal app's
Northside settings; it is stored in Keychain. Telemetry remains off until
explicitly enabled in the app.

Use `scripts/package-ios-personal.sh` to create a local unsigned Build 163
Personal package. CI rejects the Personal lane. Personal archives and IPAs are
kept under the Git-ignored `iosApp/artifacts/personal/` directory and must
never be uploaded to public GitHub releases or catalogs.

## Release guardrails

- Keep core playback, Silo Server connectivity, and other ordinary app behavior
  independent of Personal configuration.
- Keep private endpoints and signing overrides in ignored local files; keep
  telemetry credentials in Keychain.
- Do not bypass the source-history, Gitleaks, or IPA checks when distributing
  a Public build.
- A failed history scan means a private endpoint remains reachable in Git
  history. Stop publication and resolve the history exposure through the
  repository owner; do not silently disable the check.
