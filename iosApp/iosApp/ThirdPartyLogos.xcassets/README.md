# Third-party logos

This catalog holds other companies' marks, kept apart from `Assets.xcassets`,
whose NOTICE covers Silo's own brand assets.

`TMDBLogo.imageset/tmdb-logo.svg` is TMDB's approved "alt short" logo,
downloaded unmodified from <https://www.themoviedb.org/about/logos-attribution>.
It is TMDB's trademark, not Silo's, and is not covered by this repository's
license.

Silo shows it next to TMDB scores (`RatingEntryView`), as TMDB's API terms of
use allow. Keep the file unmodified (colours, proportions) and less prominent
than Silo's own branding. The image set preserves vector data, so it stays
sharp at every size from one file.

## Radio source logos (Kyro Build 159)

Kyro's Radio shows these marks on its Music Sources cards and source pages
(`KyroRadioSourceBrand`). Each is the provider's trademark, not Kyro's or
Silo's, and is not covered by this repository's license. Files are kept
unmodified; replace one by swapping the file inside its image set.

| Image set | File | Source (retrieved 2026-11-29) | SHA-256 |
|---|---|---|---|
| `RadioLogoIHeartRadio` | `iheartradio-logo.svg` | Wikimedia Commons, [File:IHeartRadio Logo.svg](https://commons.wikimedia.org/wiki/File:IHeartRadio_Logo.svg): iHeartMedia's 2025 semi-stacked colour logo. Commons lists it as public domain (simple text/geometry), trademarked. | `f3f7970f…adf0dd1` |
| `RadioLogoSiriusXM` | `siriusxm-logo.svg` | Wikimedia Commons, [File:Sirius XM logo 2023.svg](https://commons.wikimedia.org/wiki/File:Sirius_XM_logo_2023.svg): extracted from siriusxm.com, the logo introduced in November 2023. Public domain (simple text), trademarked. | `d84a4dc6…a1fba` |
| `RadioLogoMusicChoice` | `musicchoice-logo-white.png` | Music Choice's own website header (`https://www.musicchoice.com/`, image "Music Choice logo", original 484 × 186 PNG on static.wixstatic.com). The Commons file `Music-choice-logo.svg` is the older red wordmark and was not used. | `01a2ce34…46adf7` |
| `RadioLogoRadioBrowser` | `radiobrowser-logo.png` | `https://www.radio-browser.info/favicon.ico` (a 512 × 512 PNG), re-saved as `.png` without other changes. | `1218eb49…a4fbd7` |

Full SHA-256 values are recorded in `docs/kyro-development/BUILD159-IMPLEMENTATION.md` on `kyro/ios`. Marquee Experimental 4 copied these image sets unchanged from `kyro/ios` `a0bca123`.
