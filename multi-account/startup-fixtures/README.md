# Isolated startup fixture

This is original test code, not an enabled multi-account feature. Nothing edits a real IPA, installed application, production configuration, or real account data. It uses only synthetic sentinel, SQLite, and Keychain values in a separately installable fixture application.

## Implemented

The bootstrap has one UIApplicationMain. Its eager imports do not include the fixture guest graph. After UIKit is running, a main-queue decision freezes a one-shot C gate. Denial never calls dlopen. An allowed decision loads the entire guest graph, including a dependency constructor and Objective-C +load, attaches the cooperative guest view, then loads a later library whose constructor and +load repeat storage probes. No initializer waits for authorization. There is no nested event loop or second UIApplicationMain.

The fixture guest starts as a genuine arm64 executable. A tiny standalone Rust CLI imports the existing rust-core/src/container.rs module by path and calls patch_main_executable directly. It does not duplicate the binary transformation or compile the large main Rust crate. Tests run the actual existing module tests.

The bootstrap seeds only synthetic test storage. Seven guest probe phases must report authorized and successful reads of the sentinel file, SQLite row and fixture Keychain item. Denied runs require zero probes, zero load attempts, and absence of every fixture guest image. A separate eager-dependency negative control requires both dependency probes to run before authorization and the bootstrap to reject the result.

Manual launch presents a native prompt translated into Arabic, English, German, Kurmanji and Sorani. The open action uses biometric-only LocalAuthentication and denies on every failure. Automated allow and deny launch arguments bypass biometrics intentionally and only exist in this disposable fixture. They must never enter any real protection feature.

## Verified on Linux

Run test.sh for strict C state transitions under ASan and UBSan. Run test-dynamic-linux.sh for actual ELF dependency constructor timing. Denial loads nothing, allowance runs the constructor after authorization, and an eager dependency reads the synthetic sentinel before main and is detected. These are Linux results, not dyld or Keychain results.

Run cargo test --locked --manifest-path patcher/Cargo.toml for the three tests of the reused native guest transformation. A freestanding arm64 Apple Mach-O object of Gate.c also compiles with clang-21. That is only a C object, not an application build.

## Apple validation pending

No Apple SDK or Apple runtime exists on the editing host. Objective-C files have not yet compiled against UIKit. No simulator, device, actual Face ID or Keychain result has been obtained. This branch is not ready to enable any user-facing multi-account switch.

The dispatch-only workflow multi-account-startup-proof.yml builds an arm64 device IPA and arm64 simulator application, then runs denial, allowance and eager-control fixtures. Input run_simulator defaults true. Parent must review and push this separate branch and dispatch against its exact commit. If GitHub cannot discover a dispatch-only workflow absent from the default branch, do not merge it merely to dispatch. Use an approved existing branch build mechanism or add a branch-scoped push trigger with approval.

Expected artifacts are out/iphoneos/MirsaStartupProof.ipa plus SHA256 and import report, and out/iphonesimulator/{deny,allow,eager}.json. The device IPA has ad-hoc signatures and is NOT a normally installable provisioned build until the normal signing pipeline signs it. Simulator JSON proves only synthetic fixture behavior, not device behavior. Preserve exact revision and workflow result with any delivery.

## Deliberate boundary and remaining blocker

The successful UIKit path is a cooperative exported MirsaFixtureAttach entry. It deliberately does NOT call the converted guest main, because that would call UIApplicationMain for a second time in a typical arbitrary application. Therefore it does NOT prove arbitrary independently signed app lifecycle compatibility. It also does NOT isolate Keychain namespaces, existing file descriptors, absolute filesystem paths, CFPreferences, chained imports, future images, app groups, extensions or direct syscalls.

An arbitrary target still requires a reviewed mechanism to resume its native launch after asynchronous account selection without a second UIApplicationMain or a nested run loop. Switching UIApplication delegates after launch is not equivalent to delivering the original application lifecycle and is not attempted. No general multi-account signing integration or protection claim may be made from this fixture.

Even if every Apple fixture passes, the next decision is whether to support a deliberately cooperative test guest first or solve arbitrary guest startup independently. No original app's data paths or signing identity should be modified to pretend this unresolved part works.
