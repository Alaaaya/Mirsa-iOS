# App Lock and Long Screenshot add-ons: integration contract

Semantics (final): chosen at signing only. Changing means re-signing. There is no instant toggle, no crash counter and no auto-disable, and nothing here depends on a loader or manager. Each dylib is injected by the existing native inject/sign pipeline, one load command each.

## Assets
Built by addons-lock-shot/build.sh into ios-app/AddonAssets: MirsaAppLock.dylib, MirsaLongShot.dylib (arm64, iOS 15+, @rpath install names). Link only system frameworks (UIKit, LocalAuthentication, Photos, ImageIO).

## Config embedded at signing (main bundle root, JSON under 4 KB)
MirsaAppLock.json: {"enabled":true,"graceSeconds":0|60|300,"language":"en|ar|de|ckb|kmr"}. Any other grace value is treated as 0. Enabled absent means off.
MirsaLongShot.json: {"enabled":true,"language":"..."}.
Absent file means the module does nothing. Native entry points for other hosts: MirsaAppLockConfigure(NSDictionary*), MirsaLongShotConfigure(NSDictionary*).

## Info.plist keys to add to the signed target (only for the selected add-on)
NSFaceIDUsageDescription (app lock), NSPhotoLibraryAddUsageDescription (long screenshot). No entitlement is needed. Localized variants belong in InfoPlist.strings for en, ar, de, ckb, ku.
App lock en: "Unlock this app with Face ID or your device passcode." ar: "افتح التطبيق باستخدام Face ID أو رمز مرور الجهاز." de: "Entsperre die App mit Face ID oder deinem Gerätecode." ckb: "ئەپەکە بە Face ID یان کۆدی ئامێرەکەت بکەرەوە." kmr: "Sepanê bi Face ID an pêborîna cîhazê veke."
Long screenshot en: "Used to save the long screenshot you capture." ar: "يُستخدم لحفظ لقطة الشاشة الطويلة التي تلتقطها." de: "Wird verwendet, um den von dir aufgenommenen langen Screenshot zu sichern." ckb: "بۆ پاشەکەوتکردنی وێنەی شاشەی درێژی گیراوەکەت بەکاردێت." kmr: "Ji bo tomarkirina dîmena dirêj a ku te girtiye tê bikaranîn."

## Behavior and limits
App lock uses LAPolicyDeviceOwnerAuthentication (system sheet, passcode fallback), per-scene blur cover raised at willResignActive, grace measured from didEnterBackground with CLOCK_MONOTONIC (counts sleep), backward clock counts as expired. No device passcode or unavailable policy: lock turns off and a one-time notice is shown (fail open, never traps). Cancel or failure keeps the cover and offers a retry button, no loop. Not guaranteed: the first frame at cold launch can show before the cover on slow starts, and the system can refuse the policy. Not device tested.
Long screenshot: four-finger tap (three-finger gestures stay with the inspector and live edit) or an offer after the system screenshot notification. Choice: here to end, or whole page. Bounds: 120 frames, 30000 pt, 24M pixels (scale lowered first), 45 s. Cancel, backgrounding or memory warning stops it. Offset, interaction flag are always restored. Password fields refuse capture. DRM, protected video, web views, games may be blank. Lazy-loaded growth is reported, not included. Photos add-only permission at save, share sheet if denied. Temp PNGs in a private dir, purged after 1 h. Not run on UIKit here.

## Tests
core_tests.c (host, ASan+UBSan): lifecycle, grace, cancel, no passcode, clock, late scene, plan, overlap, caps. Both dylibs compile and link against the iPhoneOS 16.5 SDK with -Werror.
