# Mirsa UI polish simulator screenshots

Real `xcrun simctl io … screenshot` PNGs. Not web mockups.

## Builds
- BEFORE: `mirsa69-hark-themes` at `0629c6dd9b2ecf8f8efdd6801e49652a457471f6`, with a temporary uncommitted compile-only main-actor hop so the app could launch on Xcode 27.2. Base branch was not committed or pushed.
- AFTER: `cursor/ui-polish-visual-check-7e6e` at `e02fc046d10073422cae24ba02f496089b9f5345` (recaptured after light-theme AI dock contrast and large-type tab label fixes).

## Devices
- iPhone: simulator name `iPhone 27.2`, device type iPhone 18 Pro, iOS 27.2. Files prefixed `iPhone18Pro-`.
- iPad: simulator name `iPad 27.2`, device type iPad Air 13-inch M4, iOS 27.2. Files prefixed `iPadAir13-`. The project is iPhone-only (`TARGETED_DEVICE_FAMILY: 1`); these captures are compatibility-mode launches of the iPhone app.

## Launch
Debug simulator build, `CODE_SIGNING_ALLOWED=NO`.
`-MirsaUITestHarness -MirsaStylePage <page> -mirsa.appLanguage <ar|en> -mirsa.theme <raw>`.
Default theme raw value is `liquid`.
Large Dynamic Type files use suffix `-axl` after `xcrun simctl ui … content_size accessibility-extra-large`.

## Naming
`{device}-{lang}-{theme}-{page}.png`
