# Mirsa UI polish simulator screenshots

Real `xcrun simctl io … screenshot` PNGs. Not web mockups.

## Builds
- BEFORE: `mirsa69-hark-themes` at `0629c6dd9b2ecf8f8efdd6801e49652a457471f6`, with a temporary uncommitted compile-only main-actor hop so the app could launch on Xcode 27.2. Base branch was not committed or pushed.
- AFTER base set: `cursor/ui-polish-visual-check-7e6e` at `60cb31b4`, after the light-theme AI dock contrast and large-type tab label fixes.
- AFTER targeted recapture: `be4792c64d9d5fa3731343a44d7e7eb28359ffe6`, built from `12fc1f434bc0b3aa3a4b3a366cc0167aad7b2b5a`. Recaptured Projects, certificates, settings, and accessibility-extra-large apps/settings after project wrapping, Form contrast, and the dock Dynamic Type cap.
- AFTER Discovery and Setup recapture: `53c2c777c2bd78bb88b18db7c4541d4c2ce9d53b`, built from `1fb4e81c`. Recaptured only the four iPhone Liquid Discovery and Setup shots after placeholder, idle Search, and footnote contrast fixes.

## Devices
- iPhone: simulator name `iPhone 27.2`, device type iPhone 18 Pro, iOS 27.2. Files prefixed `iPhone18Pro-`. Shot size 1206×2622.
- iPad: simulator name `iPad 27.2`, device type iPad Air 13-inch M4, iOS 27.2. Files prefixed `iPadAir13-`. Shot size 2048×2732. The project is iPhone-only (`TARGETED_DEVICE_FAMILY: 1`); these captures are compatibility-mode launches of the iPhone app.

## Launch
Debug simulator build, `CODE_SIGNING_ALLOWED=NO`.
`-MirsaUITestHarness -MirsaStylePage <page> -mirsa.appLanguage <ar|en> -mirsa.theme <raw>`.
Default theme raw value is `liquid`.
Large Dynamic Type files use suffix `-axl` after `xcrun simctl ui … content_size accessibility-extra-large`.

## Naming
`{device}-{lang}-{theme}-{page}.png`

## Recaptured after `12fc1f43`
- `iPhone18Pro-{en,ar}-liquid-more.png`
- `iPhone18Pro-{en,ar}-liquid-certificates.png`
- `iPhone18Pro-{en,ar}-{liquid,porcelainGold,sagePaper,arcticGlass}-settings.png`
- `iPhone18Pro-{en,ar}-liquid-{apps,settings}-axl.png`

## Recaptured after `1fb4e81c`
- `iPhone18Pro-{en,ar}-liquid-discovery.png`
- `iPhone18Pro-{en,ar}-liquid-setup.png`

The other AFTER files remain from `60cb31b4`.

## Compare
`python3 scripts/ui-visual-check.py --before docs/ui-polish-screenshots/before --after docs/ui-polish-screenshots/after --out docs/ui-polish-screenshots/compare`

Current committed set: 48 paired, 39 byte-changed, 0 missing. Byte identity is coarse because the aurora backdrop animates. English iPhone Liquid Setup AFTER was byte-identical to BEFORE until the `1fb4e81c` recapture.
