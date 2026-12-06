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
Long screenshot: four-finger single tap (other tools use two-finger triple tap, three-finger double tap and three-finger long press, so there is no clash; the system screenshot offer is a second route) or an offer after the system screenshot notification. Choice: here to end, or whole page. Bounds: 120 frames, 30000 pt, 24M pixels (scale lowered first), 45 s. Cancel, backgrounding or memory warning stops it. Offset, interaction flag are always restored. Password fields refuse capture. DRM, protected video, web views, games may be blank. Lazy-loaded growth is reported, not included. Photos add-only permission at save, share sheet if denied. Temp PNGs in a private dir, purged after 1 h. Not run on UIKit here.

## Tests
core_tests.c (host, ASan+UBSan): lifecycle, grace, cancel, no passcode, clock, late scene, plan, overlap, caps. Both dylibs compile and link against the iPhoneOS 16.5 SDK with -Werror.

## Cold launch and load order
The module loads with the app, so the privacy cover is created synchronously when a scene connects and whenever a window becomes visible or key, in the same run loop turn, so it commits with that window's first frame. This is the earliest hook available to a loaded library, not a guarantee. Not covered: anything the target or an earlier-loading library draws or runs before our load, system launch screens and the OS snapshot taken before our hooks, apps that draw outside UIKit windows before one exists. The lock runs no authentication before the target loads, so there is no pre-load isolation: the target's own startup code and other injected libraries execute before unlock. It protects what is visible, not what the process does.

## Long capture signals
Posted on the main thread: MirsaAddonsLongCaptureWillBegin (after the session starts, before the first scroll) and MirsaAddonsLongCaptureDidEnd (after the scroll position is restored; userInfo result is completed, cancelled or failed), exactly once per started capture on every end path. Exported symbols MirsaAddonsLongCaptureWillBeginNotification and MirsaAddonsLongCaptureDidEndNotification hold the names; observers should use the string names.

## Cleanup regression gates
WillBegin delivery is synchronous; LSStart rechecks session identity and generation immediately afterwards before changing interaction or showing the HUD. Offset restoration uses nested finally cleanup for interaction and HUD. LSFinish posts DidEnd once from finally after the restoration attempt, marking the session ended before notifying observers. Restoration/DidEnd-observer exceptions become failure paths without bypassing busy/canvas cleanup. Python source checks: python3 addons-lock-shot/test_cleanup_source.py. LongShotCleanupTests.m exercises actual LSFinish cancellation/failure/success, repeated and reentrant finish, throwing restoration, and throwing DidEnd observers in a UIKit test host. This fixture has been SDK compiled/linked only, not executed here; device behavior remains untested.
