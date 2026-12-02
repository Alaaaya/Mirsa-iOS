Mirsa iSH pairing probe

This is step 1 only. It does not install or sign an IPA, sign in to Apple,
refresh certificates, or implement background re-signing.

Run in stock iSH on the iPhone, with LocalDevVPN connected. Permit Local Network.
The six-digit setup code is printed before advertising and before leaving iSH.
It is automatically written to /dev/clipboard (truncated, no newline) when the
device exists. No pasteboard contents are read. Paste it in Settings.
The terminal instructions use مرسى.

When /dev/location exists, opening it requests the iSH location/background
facility. Coordinates are only read into a discarded buffer, never logged,
stored or transmitted. This keeps iSH eligible for background execution while
Settings is foreground; it is not a guarantee against iOS suspension. Allow
location if comfortable, then open Settings, Privacy &
Security, Developer Mode, Pair with Mirsa. Return to iSH to see success or error.
There is a ten-minute timeout; MIRSA_PROBE_SECONDS can shorten it for testing.
A pairing error exits with nonzero status. Existing pairing files are never
overwritten.

Settings navigation

Stock upstream iSH has a native URL handler for tapped terminal links, but no
documented shell open command or /proc URL bridge was found. If a locally
installed open exists, the probe attempts App-prefs:root=Privacy&path=DEVELOPER_MODE,
then prefs:root=Privacy&path=DEVELOPER_MODE, then App-prefs: after rejected requests.
These are private, unverified URLs. Exit status 0 is NOT proof that iOS opened
the right pane, so the manual path is always shown. No Settings URL is claimed
working on a physical device. On the Linux test host the iSH-only attempt is
correctly skipped.

Protocol and advertising

The SRP responder is MIT-licensed jkcoxson/idevice at
49e95846aede47a819177fcd51fcfbf92f1087a1, vendored to make the small, auditable
preselected-PIN patch reproducible. See vendor/idevice/LICENSE.txt.
The patch adds with_setup_pin, validates six ASCII digits, and uses that code
instead of generating it after M1. No Zeus binary/source was copied or executed.

The responder performs real 3072-bit SRP with SHA-512, M5 decryption and M6
identity exchange. It does not simulate successful pairing.

Stock upstream iSH fs/sock.h does not translate IP_ADD_MEMBERSHIP,
IP_MULTICAST_IF or IP_MULTICAST_TTL. The initial mdns-sd implementation therefore
could not be used unchanged. This probe uses simple-dns to encode actual
PTR/SRV/TXT/A records for _remotepairing-pairable-host._tcp.local. and socket2
with supported SO_REUSEADDR/IP_TTL. Version 0.1.2 includes service enumeration,
puts all five records in the answer section and sends both PTR-first and
PTR-last orderings. IPv4 local/loopback and IPv6 ::1 announcements are independent
of multicast. The IPv6 socket binds [::]:0; IPv4 prefers 5353, then falls back to
an ephemeral port when occupied. Sources and failing calls/ports are printed.
No mandatory Wi-Fi check exists in this pairing-only probe. A multicast
HostUnreachable error does not stop local announcements or the pairing listener.
Addresses are refreshed every two seconds, without any external packet sent
by the UDP route-selection calls. No guessed 10.7.0.x address is hardcoded.
MIRSA_PROBE_LOCAL_ONLY=1 disables optional multicast for local-path tests.

Static examination of the publicly distributed Zeus installer (never executed,
no code copied) identifies independent IPv4 127.0.0.1:5353 and IPv6 ::1:5353
destinations, an optional [::]:0 socket, optional routed-address destinations,
and both answer orderings. This does NOT establish that a 10.7.0.x address is
the advertisement destination. The implementation here is independently written
using maintained DNS encoding and MIT-licensed SRP, not translated disassembly.
Native hostname reverse-lookup behavior exists in Zeus but is not replicated.

TTL is 15 seconds, with a goodbye on normal shutdown. Stock iSH may reject
IP_MULTICAST_TTL; local unicast still uses supported IP_TTL=255. All local-path
behavior remains experimental on physical iOS. Sending a datagram is NOT proof
that iOS accepted it or that Pair with Mirsa appears.

Verified locally

Eight tests pass, including correct/wrong SRP PIN behavior (correct reaches
decrypted M5 parsing, but the upstream test client omits remotepairing_udid,
so this is NOT full pairing), private atomic non-overwrite storage, clipboard,
DNS encoding, occupied UDP port fallback/transmission and compatible delay.
The release executable also runs in the actual upstream iSH Linux emulator,
not just qemu. Version 0.1.1 reproducibly aborted after unsupported syscall 267
(clock_nanosleep) returned ENOSYS and Rust thread sleep panicked. Version 0.1.2
uses supported poll syscall 168 directly, runs repeated announcements, and
exits cleanly with status 1 on the configured no-pairing timeout. It makes no
unsupported clock_nanosleep syscall. This identifies and fixes the reproduced
abort; the exact physical-device signal still needs rechecking.

Unverified

Physical v0.1.2 behavior, Settings visibility on cellular, full real-device SRP
pairing, native hostname resolution quirks and importing/reusing trust in Mirsa
remain unverified. Alaa reports Zeus both appears and pairs on cellular and
requires Wi-Fi only at IPA installation. This probe never installs an IPA and
therefore never requests Wi-Fi. A future installer must check/wait for Wi-Fi
only at the install phase, with Arabic guidance.


Storage contract, version 1

Only after responder.accept returns, ~/.mirsa/pairing.plist is written in a
0700 directory with mode 0600. Publishing is atomic and never replaces existing
trust. A stale .pending file can indicate interrupted disk I/O; it is not a
valid record and must not be imported.

This is a remote-pairing record, NOT a USB lockdownd pairing plist.
Upstream fields remain at the top level so RpPairingFile::from_bytes can read it.
public_key and private_key are host Ed25519 key Data, identifier is the
persistent pairing identity, and alt_irk is the phone's discovery key.
mirsa_schema is integer 1.
mirsa_host stores identifier, udid, name, model, wire_protocol_version and
the host's own alt_irk Data. These values must be reused, not regenerated.
mirsa_peer stores account_id, udid, name, model and the phone's alt_irk Data.
No Apple password, session, setup PIN, location or certificate is stored here.

iSH and native Mirsa have different sandboxes. Reuse will require an explicit
secure import into Mirsa's Keychain (ThisDeviceOnly), not reading iSH's home
directory directly or embedding secrets into a public URL. That import and
a real pair-verify/tunnel test are intentionally deferred. Future background
refresh, certificate recovery and failed-step resumption must preserve this
identity but require their own validated iOS implementation.


Version 0.1.1 device fix

Physical iOS 27/iSH confirmed download/SHA, printed code, clipboard copy and TCP
listener creation. The subsequent address-in-use failure is consistent with
the old UDP 5353 bind, now explicitly labeled. UDP binding now sets SO_REUSEADDR,
tries SO_REUSEPORT nonfatally, and tries source port 5353. If occupied or denied,
a fresh socket binds an ephemeral source port. Destination remains UDP 5353.
Syscall, protocol and port are printed on network errors; startup prints actual
source port. Set MIRSA_PROBE_FORCE_EPHEMERAL=1 to bypass source 5353 intentionally.

Ephemeral-source responses may be rejected by a conforming native mDNS client.
Avoiding the bind error is NOT proof of Settings discovery. The physical device
must verify that next. Tests deliberately hold an exclusive UDP port and verify
fallback plus actual datagram transmission. The probe still has no pairing
success claim before real SRP acceptance.

Version 0.1.3, ViSH and quiet pairing screen

bin/mirsa-pair-probe-i386 remains for iSH. bin/mirsa-pair-probe-aarch64 is
the static ARM64 musl build for ViSH's ARM64 Linux environment. It is not an
iOS Mach-O executable. Both use the same pairing protocol and storage format.
ARM64 delay uses the native Linux-supported Rust sleep implementation; the
iSH i386 build retains its supported legacy poll syscall workaround.

Default output clears the terminal and draws six block digits, centered using
TIOCGWINSZ with 80x24 fallback. Large terminals scale up to 3x3; narrow terminals
fall back to plain six digits. Exactly one Arabic caption is below the code.
Technical output, including socket errors and ports, requires --debug.
The screen is rendered again after completion with success/stop caption.
Debug mode preserves logs rather than clearing them and repeats a plain code
box last. Clipboard caption says copied ONLY if /dev/clipboard write succeeded.
If ViSH does not expose that bridge, it truthfully tells the user to type the
code instead. No claim of host clipboard integration in a full Linux guest.

10 tests pass natively and on ARM64 under qemu-aarch64; both architectures
independently deliver genuine IPv4 and IPv6 loopback DNS packets and time out
cleanly in integration tests. Default stdout/stderr contain no technical logs.
The i386 release also runs in stock upstream iSH emulator with no missing
syscalls and a clean timeout. Physical ViSH is untested. A full VM may have
guest-only loopback/NAT; native iOS Settings discovery requires usable host
network integration and is NOT established by an ARM64 build or qemu test.

Version 0.1.4, readable plain code

Device feedback showed block glyphs stretched into unreadable bars in iSH.
The default centered screen now ALWAYS uses ordinary ASCII digits, spaced
like 7 0 9 3 6 4, in a compact three-row ASCII box. No pixel/block font,
vertical scaling or enlarged Unicode numerals remain. Narrow terminals omit
the box, and very narrow ones use the contiguous six digits. Screen clear,
terminal-size centering, one Arabic caption and --debug behavior are preserved.

Version 0.1.5, captured Zeus wire compatibility

Captured real pairing-advertiser traffic inside an isolated network namespace
under qemu-i386 -strace and tcpdump -i any. Only fake Apple sign-in was
retained in a private analysis copy; fake pairing/device shortcuts were
disabled. No real credentials and no external network access were used.

Two saved 571-byte DNS fixtures prove exact byte equality against the
captured Zeus first and alternate announcements, using the captured sample
identity/port/authTag. Mirsa runtime substitutes its own fresh identity,
authTag, TCP listener port and Mirsa name. This is packet compatibility,
not proof that iOS Settings has discovered or paired with this version.

Differences fixed from v0.1.4: uncompressed DNS names, DNS TTL 600 instead
of 15, ephemeral UDP source by default, IP unicast TTL 64, alternate order
SRV/TXT/A/PTR/enumeration (not SRV/TXT/A/enumeration/PTR), display name
Mirsa plus a fresh four-digit suffix and matching Mirsa-NNNN.local hostname.
Both packets contain five answers and zero questions/authority/additional
records. TXT insertion order remains name, identifier, authTag, model,
flags, ver, minVer. Model Mac17,7; flags 1; ver 26; minVer 17.
